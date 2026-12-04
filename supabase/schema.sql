-- RealPOS phase 1 schema. Run once in Supabase SQL Editor.
-- Prices are stored GST-inclusive. Stock is kept per outlet.

create extension if not exists pgcrypto;

-- ---------- Core tables ----------
create table if not exists outlets (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  address text,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text,
  phone text,
  role text not null default 'customer' check (role in ('admin','salesman','delivery','customer')),
  outlet_id uuid references outlets(id),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists categories (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  sort int not null default 0,
  active boolean not null default true
);

create table if not exists products (
  id uuid primary key default gen_random_uuid(),
  sku text unique,
  barcode text unique,
  name text not null,
  category_id uuid references categories(id),
  hsn text,
  gst_rate numeric(5,2) not null default 18,
  mrp numeric(12,2),
  price numeric(12,2) not null check (price >= 0),
  cost numeric(12,2) default 0,
  image_url text,
  description text,
  show_online boolean not null default true,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create index if not exists products_cat_idx on products(category_id);
create index if not exists products_name_idx on products using gin (to_tsvector('simple', name));

create table if not exists stock (
  product_id uuid references products(id) on delete cascade,
  outlet_id uuid references outlets(id) on delete cascade,
  qty int not null default 0,
  reorder_level int not null default 0,
  primary key (product_id, outlet_id)
);

create table if not exists customers (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  phone text,
  kind text not null default 'URD' check (kind in ('RD','URD')),
  gstin text,
  state text,
  address text,
  user_id uuid references auth.users(id),
  created_at timestamptz not null default now()
);

create sequence if not exists bill_seq;

create table if not exists orders (
  id uuid primary key default gen_random_uuid(),
  bill_no text unique not null,
  source text not null check (source in ('online','pos','salesman')),
  outlet_id uuid references outlets(id),
  customer_id uuid references customers(id),
  created_by uuid references auth.users(id),
  status text not null default 'placed' check (status in ('placed','packed','out_for_delivery','delivered','completed','cancelled')),
  subtotal numeric(12,2) not null,
  discount numeric(12,2) not null default 0,
  total numeric(12,2) not null,
  payment_mode text not null check (payment_mode in ('cash','upi','card','credit','razorpay','cod')),
  credit_days int,
  paid boolean not null default false,
  cancel_reason text,
  cancelled_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists orders_created_idx on orders(created_at desc);
create index if not exists orders_outlet_idx on orders(outlet_id, created_at desc);

create table if not exists order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references orders(id) on delete cascade,
  product_id uuid not null references products(id),
  name text not null,
  qty int not null check (qty > 0),
  price numeric(12,2) not null,
  gst_rate numeric(5,2) not null,
  line_total numeric(12,2) not null
);
create index if not exists order_items_order_idx on order_items(order_id);

create table if not exists stock_moves (
  id bigserial primary key,
  product_id uuid references products(id),
  outlet_id uuid references outlets(id),
  change int not null,
  reason text not null,
  ref_id uuid,
  by_user uuid,
  created_at timestamptz not null default now()
);

-- ---------- Helpers ----------
create or replace function is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and role = 'admin' and active);
$$;

create or replace function is_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and role in ('admin','salesman') and active);
$$;

-- New sign-ups become customers. Promote the first admin manually (see PROGRESS.md).
create or replace function handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into profiles (id, full_name) values (new.id, coalesce(new.raw_user_meta_data->>'full_name',''));
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function handle_new_user();

-- ---------- Place order (atomic, price from DB, stock checked) ----------
create or replace function place_order(
  p_outlet uuid, p_customer uuid, p_source text, p_payment text,
  p_credit_days int, p_discount numeric, p_items jsonb
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_role text; v_user_outlet uuid;
  v_order uuid := gen_random_uuid();
  v_sub numeric(12,2) := 0; v_disc numeric(12,2) := 0;
  it jsonb; pr products%rowtype; v_qty int; v_line numeric(12,2); v_rows int;
begin
  select role, outlet_id into v_role, v_user_outlet from profiles where id = auth.uid() and active;
  if v_role is null then raise exception 'Not signed in'; end if;
  if p_source in ('pos','salesman') and v_role not in ('admin','salesman') then
    raise exception 'Not allowed'; end if;
  if v_role = 'salesman' and v_user_outlet is not null and v_user_outlet <> p_outlet then
    raise exception 'Outlet not allowed'; end if;
  if v_role = 'customer' and p_source <> 'online' then raise exception 'Not allowed'; end if;
  -- Customers can only order through place_online_order() (which sets this flag), never by calling this directly.
  if v_role = 'customer' and coalesce(current_setting('app.online_order', true), '') <> '1' then
    raise exception 'Not allowed'; end if;
  if v_role = 'admin' then v_disc := coalesce(p_discount,0); end if;  -- discounts: admin only
  if jsonb_array_length(p_items) = 0 then raise exception 'Empty order'; end if;

  insert into orders (id, bill_no, source, outlet_id, customer_id, created_by, subtotal, discount, total,
                      payment_mode, credit_days, paid)
  values (v_order, 'RP' || to_char(now(),'YY') || lpad(nextval('bill_seq')::text, 6, '0'),
          p_source, p_outlet, p_customer, auth.uid(), 0, 0, 0, p_payment, p_credit_days,
          p_payment in ('cash','upi','card'));

  for it in select * from jsonb_array_elements(p_items) loop
    v_qty := (it->>'qty')::int;
    select * into pr from products where id = (it->>'product_id')::uuid and active;
    if not found then raise exception 'Product not found'; end if;
    update stock set qty = qty - v_qty
      where product_id = pr.id and outlet_id = p_outlet and qty >= v_qty;
    get diagnostics v_rows = row_count;
    if v_rows = 0 then raise exception 'Insufficient stock for %', pr.name; end if;
    v_line := pr.price * v_qty;
    v_sub := v_sub + v_line;
    -- cost is snapshotted so margin reports stay correct after later price or cost changes
    insert into order_items (order_id, product_id, name, qty, price, gst_rate, line_total, cost)
      values (v_order, pr.id, pr.name, v_qty, pr.price, pr.gst_rate, v_line,
              coalesce((select cost from product_costs where product_id = pr.id), 0));
    insert into stock_moves (product_id, outlet_id, change, reason, ref_id, by_user)
      values (pr.id, p_outlet, -v_qty, 'sale', v_order, auth.uid());
  end loop;

  if v_disc > v_sub then v_disc := v_sub; end if;
  update orders set subtotal = v_sub, discount = v_disc, total = v_sub - v_disc where id = v_order;
  return v_order;
end $$;

-- ---------- Cancel order (admin only, restores stock) ----------
create or replace function cancel_order(p_order uuid, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare o orders%rowtype; it order_items%rowtype;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  if coalesce(trim(p_reason),'') = '' then raise exception 'Reason required'; end if;
  select * into o from orders where id = p_order for update;
  if not found then raise exception 'Order not found'; end if;
  if o.status = 'cancelled' then raise exception 'Already cancelled'; end if;
  for it in select * from order_items where order_id = p_order loop
    insert into stock (product_id, outlet_id, qty) values (it.product_id, o.outlet_id, it.qty)
      on conflict (product_id, outlet_id) do update set qty = stock.qty + excluded.qty;
    insert into stock_moves (product_id, outlet_id, change, reason, ref_id, by_user)
      values (it.product_id, o.outlet_id, it.qty, 'cancel', p_order, auth.uid());
  end loop;
  update orders set status = 'cancelled', cancel_reason = p_reason, cancelled_at = now() where id = p_order;
end $$;

-- ---------- Row Level Security ----------
alter table outlets enable row level security;
alter table profiles enable row level security;
alter table categories enable row level security;
alter table products enable row level security;
alter table stock enable row level security;
alter table customers enable row level security;
alter table orders enable row level security;
alter table order_items enable row level security;
alter table stock_moves enable row level security;

drop policy if exists outlets_read on outlets;
create policy outlets_read on outlets for select using (true);
drop policy if exists outlets_admin on outlets;
create policy outlets_admin on outlets for all using (is_admin()) with check (is_admin());

drop policy if exists profiles_self on profiles;
create policy profiles_self on profiles for select using (id = auth.uid() or is_admin());
drop policy if exists profiles_admin on profiles;
create policy profiles_admin on profiles for all using (is_admin()) with check (is_admin());

drop policy if exists categories_read on categories;
create policy categories_read on categories for select using (true);
drop policy if exists categories_admin on categories;
create policy categories_admin on categories for all using (is_admin()) with check (is_admin());

drop policy if exists products_read on products;
create policy products_read on products for select using (active or is_admin());
drop policy if exists products_admin on products;
create policy products_admin on products for all using (is_admin()) with check (is_admin());

drop policy if exists stock_read on stock;
create policy stock_read on stock for select using (is_staff());
drop policy if exists stock_admin on stock;
create policy stock_admin on stock for all using (is_admin()) with check (is_admin());

drop policy if exists customers_staff_read on customers;
create policy customers_staff_read on customers for select using (is_staff() or user_id = auth.uid());
drop policy if exists customers_staff_write on customers;
create policy customers_staff_write on customers for insert with check (is_staff());
drop policy if exists customers_admin_update on customers;
create policy customers_admin_update on customers for update using (is_admin()) with check (is_admin());

-- Orders are created only through place_order() and changed only through admin/functions.
drop policy if exists orders_read on orders;
create policy orders_read on orders for select
  using (is_admin() or created_by = auth.uid());
drop policy if exists orders_admin_update on orders;
create policy orders_admin_update on orders for update using (is_admin()) with check (is_admin());

drop policy if exists order_items_read on order_items;
create policy order_items_read on order_items for select
  using (exists (select 1 from orders o where o.id = order_id and (is_admin() or o.created_by = auth.uid())));

drop policy if exists stock_moves_admin on stock_moves;
create policy stock_moves_admin on stock_moves for select using (is_admin());

grant execute on function place_order(uuid,uuid,text,text,int,numeric,jsonb) to authenticated;
grant execute on function cancel_order(uuid,text) to authenticated;

-- Seed one outlet
insert into outlets (name) select 'Main Outlet' where not exists (select 1 from outlets);

-- ---------- Admin stock set (logs every change) ----------
create or replace function set_stock(p_product uuid, p_outlet uuid, p_qty int, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare v_old int;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  if p_qty < 0 then raise exception 'Quantity cannot be negative'; end if;
  select qty into v_old from stock where product_id = p_product and outlet_id = p_outlet for update;
  v_old := coalesce(v_old, 0);
  insert into stock (product_id, outlet_id, qty) values (p_product, p_outlet, p_qty)
    on conflict (product_id, outlet_id) do update set qty = excluded.qty;
  if p_qty <> v_old then
    insert into stock_moves (product_id, outlet_id, change, reason, by_user)
      values (p_product, p_outlet, p_qty - v_old, 'adjust: ' || coalesce(nullif(trim(p_reason),''),'manual'), auth.uid());
  end if;
end $$;
grant execute on function set_stock(uuid,uuid,int,text) to authenticated;

-- ---------- Reports (admin only, India time) ----------
create or replace function report_daily(p_date date, p_outlet uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  with o as (
    select * from orders
    where (created_at at time zone 'Asia/Kolkata')::date = p_date and (p_outlet is null or outlet_id = p_outlet)
  ), live as (select * from o where status <> 'cancelled'),
  li as (
    select oi.product_id, oi.qty, oi.line_total, oi.gst_rate, oi.cost,
           case when l.subtotal > 0 then l.total / l.subtotal else 1 end as ratio
    from order_items oi join live l on l.id = oi.order_id
  )
  select jsonb_build_object(
    'total', coalesce((select sum(total) from live), 0),
    'orders', (select count(*) from live),
    'cancelled_count', (select count(*) from o where status = 'cancelled'),
    'cancelled_amount', coalesce((select sum(total) from o where status = 'cancelled'), 0),
    'by_source', coalesce((select jsonb_agg(jsonb_build_object('k', source, 'orders', c, 'amount', a))
        from (select source, count(*) c, sum(total) a from live group by source) x), '[]'::jsonb),
    'by_payment', coalesce((select jsonb_agg(jsonb_build_object('k', payment_mode, 'orders', c, 'amount', a))
        from (select payment_mode, count(*) c, sum(total) a from live group by payment_mode) x), '[]'::jsonb),
    'by_category', coalesce((select jsonb_agg(jsonb_build_object('k', coalesce(c.name, 'Uncategorised'), 'qty', x.q, 'amount', x.a) order by x.a desc)
        from (select p.category_id, sum(li.qty) q, sum(li.line_total * li.ratio) a
              from li join products p on p.id = li.product_id group by p.category_id) x
        left join categories c on c.id = x.category_id), '[]'::jsonb),
    'top_products', coalesce((select jsonb_agg(jsonb_build_object('k', x.name, 'qty', x.q, 'amount', x.a) order by x.a desc)
        from (select p.name, sum(li.qty) q, sum(li.line_total * li.ratio) a
              from li join products p on p.id = li.product_id group by p.name order by sum(li.line_total * li.ratio) desc limit 5) x), '[]'::jsonb),
    'profit', coalesce((select sum(li.line_total * li.ratio / (1 + li.gst_rate / 100) - coalesce(li.cost, pc.cost, 0) * li.qty)
        from li join products p on p.id = li.product_id left join product_costs pc on pc.product_id = p.id), 0)
  ) into r;
  return r;
end $$;

create or replace function report_averages(p_date date, p_outlet uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_ms date := date_trunc('month', p_date)::date;
  v_pm date := (date_trunc('month', p_date) - interval '1 month')::date;
  v_fy date := make_date(case when extract(month from p_date) >= 4 then extract(year from p_date)::int else extract(year from p_date)::int - 1 end, 4, 1);
  v_from date; r jsonb; v_months int; v_pm_days int;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  v_from := least(v_fy, v_pm);
  v_months := ((extract(year from p_date)::int - extract(year from v_fy)::int) * 12 + extract(month from p_date)::int - extract(month from v_fy)::int) + 1;
  v_pm_days := (v_ms - v_pm);
  with d as (
    select (created_at at time zone 'Asia/Kolkata')::date as day, sum(total) as amt
    from orders
    where status <> 'cancelled' and (p_outlet is null or outlet_id = p_outlet)
      and (created_at at time zone 'Asia/Kolkata')::date between v_from and p_date
    group by 1
  )
  select jsonb_build_object(
    'prev_day', coalesce((select amt from d where day = p_date - 1), 0),
    'month_total', coalesce((select sum(amt) from d where day >= v_ms), 0),
    'month_avg_daily', coalesce((select sum(amt) from d where day >= v_ms), 0) / (p_date - v_ms + 1),
    'last_month_total', coalesce((select sum(amt) from d where day >= v_pm and day < v_ms), 0),
    'last_month_avg_daily', coalesce((select sum(amt) from d where day >= v_pm and day < v_ms), 0) / v_pm_days,
    'fy_total', coalesce((select sum(amt) from d where day >= v_fy), 0),
    'fy_avg_daily', coalesce((select sum(amt) from d where day >= v_fy), 0) / (p_date - v_fy + 1),
    'fy_avg_monthly', coalesce((select sum(amt) from d where day >= v_fy), 0) / v_months,
    'best_day', (select jsonb_build_object('day', day, 'amount', amt) from d where day >= v_fy order by amt desc limit 1),
    'fy_start', v_fy
  ) into r;
  return r;
end $$;

grant execute on function report_daily(date, uuid) to authenticated;
grant execute on function report_averages(date, uuid) to authenticated;

-- =====================================================================
-- Step 7: suppliers, purchase orders, purchase entry, physical stock audit
-- =====================================================================
create sequence if not exists purchase_seq;
create sequence if not exists po_seq;

create table if not exists suppliers (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  gstin text, phone text, address text,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists purchase_orders (
  id uuid primary key default gen_random_uuid(),
  po_no text unique not null,
  supplier_id uuid references suppliers(id),
  outlet_id uuid references outlets(id),
  status text not null default 'draft' check (status in ('draft','sent','partial','received','cancelled')),
  expected_date date, notes text,
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);
create table if not exists po_items (
  id uuid primary key default gen_random_uuid(),
  po_id uuid not null references purchase_orders(id) on delete cascade,
  product_id uuid not null references products(id),
  qty int not null check (qty > 0),
  received_qty int not null default 0,
  cost numeric(12,2) not null default 0
);

create table if not exists purchases (
  id uuid primary key default gen_random_uuid(),
  entry_no text unique not null,
  supplier_id uuid references suppliers(id),
  outlet_id uuid references outlets(id),
  invoice_no text, invoice_date date,
  total numeric(12,2) not null default 0,
  paid_amount numeric(12,2) not null default 0,
  status text not null default 'received' check (status in ('received','cancelled')),
  po_id uuid references purchase_orders(id),
  cancel_reason text, cancelled_at timestamptz,
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);
create unique index if not exists purchases_inv_uq on purchases (supplier_id, lower(invoice_no))
  where status = 'received' and invoice_no is not null;
create index if not exists purchases_created_idx on purchases (created_at desc);
create table if not exists purchase_items (
  id uuid primary key default gen_random_uuid(),
  purchase_id uuid not null references purchases(id) on delete cascade,
  product_id uuid not null references products(id),
  name text not null,
  qty int not null check (qty > 0),
  cost numeric(12,2) not null,
  gst_rate numeric(5,2) not null,
  line_total numeric(12,2) not null
);

create table if not exists stock_audits (
  id uuid primary key default gen_random_uuid(),
  outlet_id uuid not null references outlets(id),
  note text,
  status text not null default 'open' check (status in ('open','applied')),
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  applied_at timestamptz
);
create table if not exists stock_audit_items (
  audit_id uuid not null references stock_audits(id) on delete cascade,
  product_id uuid not null references products(id),
  system_qty int not null,
  counted_qty int check (counted_qty is null or counted_qty >= 0),
  reason text,
  primary key (audit_id, product_id)
);

alter table suppliers enable row level security;
alter table purchase_orders enable row level security;
alter table po_items enable row level security;
alter table purchases enable row level security;
alter table purchase_items enable row level security;
alter table stock_audits enable row level security;
alter table stock_audit_items enable row level security;
drop policy if exists suppliers_admin on suppliers;
create policy suppliers_admin on suppliers for all using (is_admin()) with check (is_admin());
drop policy if exists po_admin on purchase_orders;
create policy po_admin on purchase_orders for all using (is_admin()) with check (is_admin());
drop policy if exists po_items_admin on po_items;
create policy po_items_admin on po_items for all using (is_admin()) with check (is_admin());
drop policy if exists purchases_admin_read on purchases;
create policy purchases_admin_read on purchases for select using (is_admin());
drop policy if exists purchase_items_admin_read on purchase_items;
create policy purchase_items_admin_read on purchase_items for select using (is_admin());
drop policy if exists audits_admin on stock_audits;
create policy audits_admin on stock_audits for select using (is_admin());
drop policy if exists audit_items_admin on stock_audit_items;
create policy audit_items_admin on stock_audit_items for all using (is_admin()) with check (is_admin());

-- Purchase order (atomic)
create or replace function create_po(p_supplier uuid, p_outlet uuid, p_expected date, p_notes text, p_items jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid := gen_random_uuid();
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  if p_items is null or jsonb_array_length(p_items) = 0 then raise exception 'Add at least one item'; end if;
  insert into purchase_orders (id, po_no, supplier_id, outlet_id, expected_date, notes, created_by)
  values (v_id, 'PO' || to_char(now(),'YY') || lpad(nextval('po_seq')::text, 5, '0'), p_supplier, p_outlet, p_expected, p_notes, auth.uid());
  insert into po_items (po_id, product_id, qty, cost)
  select v_id, (x->>'product_id')::uuid, (x->>'qty')::int, coalesce((x->>'cost')::numeric, 0)
  from jsonb_array_elements(p_items) x;
  return v_id;
end $$;

-- Purchase bill entry: increases stock, updates latest cost, optionally receives against a PO
create or replace function create_purchase(p_supplier uuid, p_outlet uuid, p_invoice_no text, p_invoice_date date,
  p_paid numeric, p_po uuid, p_items jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid := gen_random_uuid(); v_total numeric(12,2) := 0; it jsonb; pr products%rowtype;
        v_qty int; v_cost numeric; v_line numeric(12,2);
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  if p_items is null or jsonb_array_length(p_items) = 0 then raise exception 'Add at least one item'; end if;
  if coalesce(p_paid, 0) < 0 then raise exception 'Paid amount cannot be negative'; end if;
  insert into purchases (id, entry_no, supplier_id, outlet_id, invoice_no, invoice_date, po_id, created_by)
  values (v_id, 'PU' || to_char(now(),'YY') || lpad(nextval('purchase_seq')::text, 5, '0'), p_supplier, p_outlet,
          nullif(trim(p_invoice_no), ''), coalesce(p_invoice_date, current_date), p_po, auth.uid());
  for it in select * from jsonb_array_elements(p_items) loop
    v_qty := (it->>'qty')::int; v_cost := (it->>'cost')::numeric;
    if v_qty <= 0 or v_cost < 0 then raise exception 'Invalid quantity or cost'; end if;
    select * into pr from products where id = (it->>'product_id')::uuid;
    if not found then raise exception 'Product not found'; end if;
    v_line := round(v_qty * v_cost, 2); v_total := v_total + v_line;
    insert into purchase_items (purchase_id, product_id, name, qty, cost, gst_rate, line_total)
      values (v_id, pr.id, pr.name, v_qty, v_cost, pr.gst_rate, v_line);
    insert into stock (product_id, outlet_id, qty) values (pr.id, p_outlet, v_qty)
      on conflict (product_id, outlet_id) do update set qty = stock.qty + excluded.qty;
    insert into stock_moves (product_id, outlet_id, change, reason, ref_id, by_user)
      values (pr.id, p_outlet, v_qty, 'purchase', v_id, auth.uid());
    insert into product_costs (product_id, cost) values (pr.id, v_cost) on conflict (product_id) do update set cost = excluded.cost;
    if p_po is not null then
      update po_items set received_qty = received_qty + v_qty where po_id = p_po and product_id = pr.id;
    end if;
  end loop;
  update purchases set total = v_total, paid_amount = least(coalesce(p_paid, 0), v_total) where id = v_id;
  if p_po is not null then
    update purchase_orders set status = case when exists (select 1 from po_items where po_id = p_po and received_qty < qty)
      then 'partial' else 'received' end where id = p_po and status <> 'cancelled';
  end if;
  return v_id;
end $$;

-- Cancel purchase: reverses stock; refuses if that stock has already been sold
create or replace function cancel_purchase(p_purchase uuid, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare pu purchases%rowtype; it purchase_items%rowtype; v_rows int;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Reason required'; end if;
  select * into pu from purchases where id = p_purchase for update;
  if not found then raise exception 'Purchase not found'; end if;
  if pu.status = 'cancelled' then raise exception 'Already cancelled'; end if;
  for it in select * from purchase_items where purchase_id = p_purchase loop
    update stock set qty = qty - it.qty where product_id = it.product_id and outlet_id = pu.outlet_id and qty >= it.qty;
    get diagnostics v_rows = row_count;
    if v_rows = 0 then raise exception 'Cannot cancel: stock of % has already been sold or adjusted', it.name; end if;
    insert into stock_moves (product_id, outlet_id, change, reason, ref_id, by_user)
      values (it.product_id, pu.outlet_id, -it.qty, 'purchase_cancel', p_purchase, auth.uid());
    if pu.po_id is not null then
      update po_items set received_qty = greatest(0, received_qty - it.qty) where po_id = pu.po_id and product_id = it.product_id;
    end if;
  end loop;
  if pu.po_id is not null then
    update purchase_orders set status = case when exists (select 1 from po_items where po_id = pu.po_id and received_qty > 0)
      then 'partial' else 'sent' end where id = pu.po_id and status in ('received','partial');
  end if;
  update purchases set status = 'cancelled', cancel_reason = p_reason, cancelled_at = now() where id = p_purchase;
end $$;

create or replace function record_purchase_payment(p_purchase uuid, p_amount numeric) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  if coalesce(p_amount, 0) <= 0 then raise exception 'Enter an amount above zero'; end if;
  update purchases set paid_amount = least(total, paid_amount + p_amount) where id = p_purchase and status = 'received';
  if not found then raise exception 'Purchase not found or cancelled'; end if;
end $$;

-- Physical stock audit (admin only): snapshot, count, apply with reasons
create or replace function start_audit(p_outlet uuid, p_note text, p_category uuid default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_id uuid := gen_random_uuid();
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  if exists (select 1 from stock_audits where outlet_id = p_outlet and status = 'open') then
    raise exception 'An audit is already open for this outlet'; end if;
  insert into stock_audits (id, outlet_id, note, created_by) values (v_id, p_outlet, p_note, auth.uid());
  insert into stock_audit_items (audit_id, product_id, system_qty)
  select v_id, p.id, coalesce(s.qty, 0)
  from products p left join stock s on s.product_id = p.id and s.outlet_id = p_outlet
  where p.active and (p_category is null or p.category_id = p_category);
  return v_id;
end $$;

create or replace function apply_audit(p_audit uuid) returns int
language plpgsql security definer set search_path = public as $$
declare a stock_audits%rowtype; it stock_audit_items%rowtype; v_cur int; v_changed int := 0;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  select * into a from stock_audits where id = p_audit for update;
  if not found then raise exception 'Audit not found'; end if;
  if a.status <> 'open' then raise exception 'Audit already applied'; end if;
  if exists (select 1 from stock_audit_items where audit_id = p_audit and counted_qty is not null
             and counted_qty <> system_qty and coalesce(trim(reason), '') = '') then
    raise exception 'Select a reason for every mismatch before applying'; end if;
  for it in select * from stock_audit_items where audit_id = p_audit and counted_qty is not null loop
    select qty into v_cur from stock where product_id = it.product_id and outlet_id = a.outlet_id for update;
    v_cur := coalesce(v_cur, 0);
    if v_cur <> it.counted_qty then
      insert into stock (product_id, outlet_id, qty) values (it.product_id, a.outlet_id, it.counted_qty)
        on conflict (product_id, outlet_id) do update set qty = excluded.qty;
      insert into stock_moves (product_id, outlet_id, change, reason, ref_id, by_user)
        values (it.product_id, a.outlet_id, it.counted_qty - v_cur, 'audit: ' || coalesce(nullif(trim(it.reason), ''), 'count'), p_audit, auth.uid());
      v_changed := v_changed + 1;
    end if;
  end loop;
  update stock_audits set status = 'applied', applied_at = now() where id = p_audit;
  return v_changed;
end $$;

grant execute on function create_po(uuid,uuid,date,text,jsonb) to authenticated;
grant execute on function create_purchase(uuid,uuid,text,date,numeric,uuid,jsonb) to authenticated;
grant execute on function cancel_purchase(uuid,text) to authenticated;
grant execute on function record_purchase_payment(uuid,numeric) to authenticated;
grant execute on function start_audit(uuid,text,uuid) to authenticated;
grant execute on function apply_audit(uuid) to authenticated;

-- =====================================================================
-- Step 8: storefront. Cost price moved to an admin-only table, settings,
-- online orders (COD first), public stock check.
-- =====================================================================

-- Cost price must never be readable by the public API, so it lives in its own admin-only table.
create table if not exists product_costs (
  product_id uuid primary key references products(id) on delete cascade,
  cost numeric(12,2) not null default 0
);
alter table product_costs enable row level security;
drop policy if exists product_costs_admin on product_costs;
create policy product_costs_admin on product_costs for all using (is_admin()) with check (is_admin());
do $$ begin
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'products' and column_name = 'cost') then
    insert into product_costs (product_id, cost) select id, coalesce(cost, 0) from products on conflict (product_id) do nothing;
    alter table products drop column cost;
  end if;
end $$;

-- Admin-editable settings (public can read; only admin can change)
create table if not exists settings (
  key text primary key,
  value jsonb not null,
  updated_at timestamptz not null default now()
);
alter table settings enable row level security;
drop policy if exists settings_read on settings;
drop policy if exists settings_admin on settings;
drop policy if exists settings_read on settings;
create policy settings_read on settings for select using (true);
drop policy if exists settings_admin on settings;
create policy settings_admin on settings for all using (is_admin()) with check (is_admin());
insert into settings (key, value) values
  ('shop_name', to_jsonb('RealPOS'::text)),
  ('shop_state', to_jsonb('Maharashtra'::text)),
  ('announcement', to_jsonb(''::text)),
  ('delivery_charge', to_jsonb(50)),
  ('free_delivery_above', to_jsonb(1000)),
  ('min_order', to_jsonb(0)),
  ('delivery_pincodes', '[]'::jsonb)
on conflict (key) do nothing;

-- Delivery details on orders
alter table orders add column if not exists fulfilment text not null default 'counter';
alter table orders add column if not exists delivery_charge numeric(12,2) not null default 0;
alter table orders add column if not exists delivery_address text;
alter table orders add column if not exists delivery_pincode text;
alter table orders add column if not exists delivery_phone text;
alter table orders add column if not exists note text;

-- Customers may create and read their own customer record
drop policy if exists customers_self_insert on customers;
drop policy if exists customers_self_update on customers;
drop policy if exists customers_self_insert on customers;
create policy customers_self_insert on customers for insert with check (user_id = auth.uid());
drop policy if exists customers_self_update on customers;
create policy customers_self_update on customers for update using (user_id = auth.uid()) with check (user_id = auth.uid());

-- Which outlet serves online orders (setting 'online_outlet', else the first active outlet)
create or replace function online_outlet_id() returns uuid
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select (value #>> '{}')::uuid from settings where key = 'online_outlet'),
    (select id from outlets where active order by created_at limit 1));
$$;

-- Public stock check: returns a capped quantity so exact inventory is not exposed
create or replace function store_stock(p_ids uuid[]) returns table (product_id uuid, qty int)
language sql stable security definer set search_path = public as $$
  select s.product_id, least(s.qty, 20)
  from stock s where s.outlet_id = online_outlet_id() and s.product_id = any(p_ids) and s.qty > 0;
$$;

-- Online order (cash on delivery for now). Prices and stock are always taken from the database.
create or replace function place_online_order(p_items jsonb, p_name text, p_phone text, p_address text,
  p_pincode text, p_fulfilment text, p_payment text, p_note text) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_outlet uuid := online_outlet_id(); v_cust uuid; v_order uuid; v_sub numeric(12,2);
  v_charge numeric(12,2) := 0; v_state text; v_pins jsonb;
  v_min numeric := coalesce((select (value #>> '{}')::numeric from settings where key = 'min_order'), 0);
  v_fee numeric := coalesce((select (value #>> '{}')::numeric from settings where key = 'delivery_charge'), 0);
  v_free numeric := coalesce((select (value #>> '{}')::numeric from settings where key = 'free_delivery_above'), 0);
begin
  if auth.uid() is null then raise exception 'Please sign in to place an order'; end if;
  if p_payment not in ('cod','razorpay') then raise exception 'Choose a payment method'; end if;
  if p_payment = 'cod' and not coalesce((select (value #>> '{}')::boolean from settings where key = 'cod_enabled'), true) then
    raise exception 'Cash on delivery is not available'; end if;
  if p_payment = 'razorpay' and not coalesce((select (value #>> '{}')::boolean from settings where key = 'razorpay_enabled'), false) then
    raise exception 'Online payment is not available'; end if;
  perform release_unpaid();
  if p_fulfilment not in ('delivery','pickup') then raise exception 'Choose delivery or pickup'; end if;
  if coalesce(trim(p_name), '') = '' or coalesce(trim(p_phone), '') = '' then raise exception 'Name and phone are required'; end if;
  if p_fulfilment = 'delivery' then
    if coalesce(trim(p_address), '') = '' then raise exception 'Delivery address is required'; end if;
    select value into v_pins from settings where key = 'delivery_pincodes';
    if v_pins is not null and jsonb_array_length(v_pins) > 0 and not (v_pins ? trim(coalesce(p_pincode, ''))) then
      raise exception 'Sorry, we do not deliver to this pincode yet'; end if;
  end if;
  v_state := coalesce((select value #>> '{}' from settings where key = 'shop_state'), 'Maharashtra');

  select id into v_cust from customers where user_id = auth.uid() limit 1;
  if v_cust is null then
    insert into customers (name, phone, kind, state, address, user_id)
    values (trim(p_name), trim(p_phone), 'URD', v_state, nullif(trim(p_address), ''), auth.uid()) returning id into v_cust;
  else
    update customers set name = trim(p_name), phone = trim(p_phone), address = coalesce(nullif(trim(p_address), ''), address) where id = v_cust;
  end if;

  perform set_config('app.online_order', '1', true);
  v_order := place_order(v_outlet, v_cust, 'online', p_payment, null, 0, p_items);
  select subtotal into v_sub from orders where id = v_order;
  if v_sub < v_min then raise exception 'Minimum order value is %', v_min; end if;
  if p_fulfilment = 'delivery' and (v_free <= 0 or v_sub < v_free) then v_charge := v_fee; end if;
  update orders set fulfilment = p_fulfilment, delivery_charge = v_charge, delivery_address = nullif(trim(p_address), ''),
    delivery_pincode = nullif(trim(p_pincode), ''), delivery_phone = trim(p_phone), delivery_name = trim(p_name), note = nullif(trim(p_note), '')
  where id = v_order;
  return v_order;
end $$;

grant execute on function online_outlet_id() to anon, authenticated;
grant execute on function store_stock(uuid[]) to anon, authenticated;
grant execute on function place_online_order(jsonb,text,text,text,text,text,text,text) to authenticated;

-- =====================================================================
-- Step 9: delivery (assign, status flow, COD cash settlement)
-- =====================================================================
alter table orders add column if not exists delivery_name text;
alter table orders add column if not exists assigned_to uuid references auth.users(id);
alter table orders add column if not exists assigned_at timestamptz;
alter table orders add column if not exists delivered_at timestamptz;
alter table orders add column if not exists fail_reason text;
alter table orders add column if not exists cod_collected numeric(12,2) not null default 0;
alter table orders add column if not exists cod_settled boolean not null default false;
alter table orders add column if not exists settled_at timestamptz;
create index if not exists orders_assigned_idx on orders (assigned_to, status);

alter table orders drop constraint if exists orders_status_check;
alter table orders add constraint orders_status_check
  check (status in ('placed','packed','out_for_delivery','delivered','completed','cancelled','failed'));

-- Delivery staff can read only the orders assigned to them
drop policy if exists orders_delivery_read on orders;
create policy orders_delivery_read on orders for select using (assigned_to = auth.uid());
drop policy if exists order_items_delivery_read on order_items;
create policy order_items_delivery_read on order_items for select
  using (exists (select 1 from orders o where o.id = order_id and o.assigned_to = auth.uid()));

create or replace function assign_delivery(p_order uuid, p_user uuid) returns void
language plpgsql security definer set search_path = public as $$
declare o orders%rowtype;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  select * into o from orders where id = p_order for update;
  if not found then raise exception 'Order not found'; end if;
  if o.fulfilment <> 'delivery' then raise exception 'Only delivery orders can be assigned'; end if;
  if o.status not in ('placed','packed','out_for_delivery','failed') then raise exception 'This order can no longer be assigned'; end if;
  if p_user is not null and not exists (select 1 from profiles where id = p_user and role = 'delivery' and active) then
    raise exception 'Choose an active delivery person'; end if;
  update orders set assigned_to = p_user, assigned_at = case when p_user is null then null else now() end where id = p_order;
end $$;

create or replace function set_delivery_status(p_order uuid, p_status text, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare o orders%rowtype; v_admin boolean := is_admin(); v_pay numeric(12,2);
begin
  select * into o from orders where id = p_order for update;
  if not found then raise exception 'Order not found'; end if;
  if o.fulfilment not in ('delivery','pickup') then raise exception 'Not a delivery or pickup order'; end if;
  if not v_admin and not (o.assigned_to = auth.uid()
      and exists (select 1 from profiles where id = auth.uid() and role = 'delivery' and active)) then
    raise exception 'Not allowed'; end if;
  v_pay := o.total + o.delivery_charge;
  if o.payment_mode = 'razorpay' and not o.paid and p_status in ('packed','out_for_delivery','completed') then
    raise exception 'Online payment has not been received for this order'; end if;

  if o.fulfilment = 'delivery' then
    if o.status = 'placed' and p_status = 'packed' then
      if not v_admin then raise exception 'Admin only'; end if;
    elsif o.status = 'packed' and p_status = 'out_for_delivery' then
      if o.assigned_to is null then raise exception 'Assign a delivery person first'; end if;
    elsif o.status = 'failed' and p_status = 'out_for_delivery' then
      if not v_admin then raise exception 'Admin only'; end if;
      if o.assigned_to is null then raise exception 'Assign a delivery person first'; end if;
    elsif o.status = 'out_for_delivery' and p_status = 'delivered' then
      null;
    elsif o.status = 'out_for_delivery' and p_status = 'failed' then
      if coalesce(trim(p_note), '') = '' then raise exception 'Reason required'; end if;
    else
      raise exception 'Cannot move from % to %', o.status, p_status;
    end if;
  else
    if not v_admin then raise exception 'Admin only'; end if;
    if not ((o.status = 'placed' and p_status = 'packed') or (o.status = 'packed' and p_status = 'completed')) then
      raise exception 'Cannot move from % to %', o.status, p_status; end if;
  end if;

  update orders set
    status = p_status,
    fail_reason = case when p_status = 'failed' then p_note else fail_reason end,
    delivered_at = case when p_status in ('delivered','completed') then now() else delivered_at end,
    paid = case when p_status in ('delivered','completed') then true else paid end,
    cod_collected = case when p_status in ('delivered','completed') and payment_mode = 'cod' then v_pay else cod_collected end,
    cod_settled = case when p_status = 'completed' then true else cod_settled end
  where id = p_order;
end $$;

-- Admin receives the cash from a delivery person
create or replace function settle_cod(p_user uuid) returns numeric
language plpgsql security definer set search_path = public as $$
declare v numeric;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  with u as (
    update orders set cod_settled = true, settled_at = now()
    where assigned_to = p_user and status = 'delivered' and payment_mode = 'cod' and not cod_settled
    returning cod_collected)
  select coalesce(sum(cod_collected), 0) into v from u;
  return v;
end $$;

grant execute on function assign_delivery(uuid,uuid) to authenticated;
grant execute on function set_delivery_status(uuid,text,text) to authenticated;
grant execute on function settle_cod(uuid) to authenticated;

-- =====================================================================
-- Step 10: admin-editable content (banners, pages), settings, online payment support
-- =====================================================================
create table if not exists banners (
  id uuid primary key default gen_random_uuid(),
  image_url text not null,
  title text, subtitle text, link text,
  sort int not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create table if not exists pages (
  slug text primary key check (slug ~ '^[a-z0-9-]+$'),
  title text not null,
  body text not null default '',
  sort int not null default 0,
  active boolean not null default true,
  updated_at timestamptz not null default now()
);
alter table banners enable row level security;
alter table pages enable row level security;
drop policy if exists banners_read on banners;
drop policy if exists banners_admin on banners;
drop policy if exists pages_read on pages;
drop policy if exists pages_admin on pages;
create policy banners_read on banners for select using (active or is_admin());
create policy banners_admin on banners for all using (is_admin()) with check (is_admin());
create policy pages_read on pages for select using (active or is_admin());
create policy pages_admin on pages for all using (is_admin()) with check (is_admin());

-- Placeholder policy pages. Replace with your own text in Admin > Content (not legal advice).
insert into pages (slug, title, body, sort) values
 ('privacy', 'Privacy Policy', E'# Privacy Policy\nWe collect your name, phone number, address and order history only to process and deliver your orders and to support you.\nWe do not sell your personal data. Payment details are handled by our payment partner and are never stored on our servers.\nTo ask for a copy of your data or to have it deleted, contact us using the phone number shown on this site.', 1),
 ('terms', 'Terms & Conditions', E'# Terms & Conditions\nBy placing an order you confirm that the details you provide are correct.\nPrices are in Indian Rupees and include applicable GST unless stated otherwise.\nWe may cancel an order if an item is unavailable or a pricing error is found, and any payment made will be refunded.', 2),
 ('refund', 'Returns & Refunds', E'# Returns & Refunds\nIf your product is damaged, defective or not what you ordered, contact us within 7 days of delivery.\nApproved returns are refunded to the original payment method, or in cash for cash-on-delivery orders.\nProducts covered by a manufacturer warranty are handled as per the manufacturer''s terms.', 3),
 ('shipping', 'Shipping & Delivery', E'# Shipping & Delivery\nWe deliver to the pincodes shown at checkout. Delivery charges, if any, are shown before you place your order.\nYou can also choose store pickup. We will contact you on the phone number you provide.\nIf we cannot reach you at the time of delivery, we will reattempt after contacting you.', 4)
on conflict (slug) do nothing;

insert into settings (key, value) values
  ('shop_address', to_jsonb('Shop address, City, Maharashtra'::text)),
  ('shop_phone', to_jsonb('+91 00000 00000'::text)),
  ('shop_gstin', to_jsonb('27XXXXXXXXXXXXX'::text)),
  ('logo_url', to_jsonb(''::text)),
  ('brand_color', to_jsonb('#0c831f'::text)),
  ('hero_title', to_jsonb('Shop online, pay on delivery'::text)),
  ('hero_subtitle', to_jsonb(''::text)),
  ('footer_text', to_jsonb(''::text)),
  ('whatsapp', to_jsonb(''::text)),
  ('cod_enabled', 'true'::jsonb),
  ('razorpay_enabled', 'false'::jsonb)
on conflict (key) do nothing;

-- Online payments (Razorpay): fields filled by the payment edge functions only
alter table orders add column if not exists razorpay_order_id text;
alter table orders add column if not exists razorpay_payment_id text;

-- Online-payment orders that were never paid hold stock; release it after 45 minutes.
-- Runs lazily whenever a new online order is placed or an admin opens Orders / Dashboard.
create or replace function release_unpaid() returns int
language plpgsql security definer set search_path = public as $$
declare o orders%rowtype; it order_items%rowtype; n int := 0;
begin
  for o in select * from orders
           where payment_mode = 'razorpay' and not paid and status = 'placed'
             and created_at < now() - interval '45 minutes'
           for update skip locked loop
    for it in select * from order_items where order_id = o.id loop
      insert into stock (product_id, outlet_id, qty) values (it.product_id, o.outlet_id, it.qty)
        on conflict (product_id, outlet_id) do update set qty = stock.qty + excluded.qty;
      insert into stock_moves (product_id, outlet_id, change, reason, ref_id)
        values (it.product_id, o.outlet_id, it.qty, 'payment_timeout', o.id);
    end loop;
    update orders set status = 'cancelled', cancel_reason = 'Online payment not completed', cancelled_at = now() where id = o.id;
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------- Hardening: anonymous visitors may not call write/admin functions ----------
-- (is_admin/is_staff stay callable: row-level-security policies evaluate them for every visitor.)
revoke execute on function place_order(uuid,uuid,text,text,int,numeric,jsonb) from public, anon;
revoke execute on function cancel_order(uuid,text) from public, anon;
revoke execute on function set_stock(uuid,uuid,int,text) from public, anon;
revoke execute on function report_daily(date,uuid) from public, anon;
revoke execute on function report_averages(date,uuid) from public, anon;
revoke execute on function create_po(uuid,uuid,date,text,jsonb) from public, anon;
revoke execute on function create_purchase(uuid,uuid,text,date,numeric,uuid,jsonb) from public, anon;
revoke execute on function cancel_purchase(uuid,text) from public, anon;
revoke execute on function record_purchase_payment(uuid,numeric) from public, anon;
revoke execute on function start_audit(uuid,text,uuid) from public, anon;
revoke execute on function apply_audit(uuid) from public, anon;
revoke execute on function assign_delivery(uuid,uuid) from public, anon;
revoke execute on function set_delivery_status(uuid,text,text) from public, anon;
revoke execute on function settle_cod(uuid) from public, anon;
revoke execute on function place_online_order(jsonb,text,text,text,text,text,text,text) from public, anon;
revoke execute on function release_unpaid() from public, anon;
grant execute on function release_unpaid() to authenticated;
revoke execute on function handle_new_user() from public, anon, authenticated;
grant execute on function place_order(uuid,uuid,text,text,int,numeric,jsonb) to authenticated;
grant execute on function cancel_order(uuid,text) to authenticated;
grant execute on function set_stock(uuid,uuid,int,text) to authenticated;
grant execute on function report_daily(date,uuid) to authenticated;
grant execute on function report_averages(date,uuid) to authenticated;
grant execute on function create_po(uuid,uuid,date,text,jsonb) to authenticated;
grant execute on function create_purchase(uuid,uuid,text,date,numeric,uuid,jsonb) to authenticated;
grant execute on function cancel_purchase(uuid,text) to authenticated;
grant execute on function record_purchase_payment(uuid,numeric) to authenticated;
grant execute on function start_audit(uuid,text,uuid) to authenticated;
grant execute on function apply_audit(uuid) to authenticated;
grant execute on function assign_delivery(uuid,uuid) to authenticated;
grant execute on function set_delivery_status(uuid,text,text) to authenticated;
grant execute on function settle_cod(uuid) to authenticated;
grant execute on function place_online_order(jsonb,text,text,text,text,text,text,text) to authenticated;


-- ---------- Table access for the API roles (RLS still applies) ----------
grant usage on schema public to anon, authenticated;
grant select on all tables in schema public to anon, authenticated;
grant insert, update, delete on all tables in schema public to authenticated;
grant usage, select on all sequences in schema public to anon, authenticated;
alter default privileges in schema public grant select on tables to anon, authenticated;
alter default privileges in schema public grant insert, update, delete on tables to authenticated;
alter default privileges in schema public grant usage, select on sequences to anon, authenticated;


-- =====================================================================
-- Step 11: coupons (amount, percent, free delivery; all items, categories or products)
-- Safe to run again. Everything is checked in the database, never trusted from the browser.
-- =====================================================================
create table if not exists coupons (
  id uuid primary key default gen_random_uuid(),
  code text not null check (code ~ '^[A-Z0-9_-]{3,30}$'),
  description text,
  kind text not null check (kind in ('percent','amount','free_delivery')),
  value numeric(12,2) not null default 0,
  max_discount numeric(12,2) check (max_discount is null or max_discount > 0),
  min_order numeric(12,2) not null default 0 check (min_order >= 0),
  applies_to text not null default 'all' check (applies_to in ('all','categories','products')),
  category_ids uuid[] not null default '{}',
  product_ids uuid[] not null default '{}',
  starts_at timestamptz,
  ends_at timestamptz,
  usage_limit int check (usage_limit is null or usage_limit > 0),
  per_user_limit int default 1 check (per_user_limit is null or per_user_limit > 0),
  first_order_only boolean not null default false,
  is_public boolean not null default false,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  constraint coupons_value_chk check (kind = 'free_delivery' or value > 0),
  constraint coupons_pct_chk check (kind <> 'percent' or value <= 100)
);
create unique index if not exists coupons_code_uq on coupons (code);
alter table coupons enable row level security;
drop policy if exists coupons_admin on coupons;
create policy coupons_admin on coupons for all using (is_admin()) with check (is_admin());

alter table orders add column if not exists coupon_id uuid references coupons(id);
alter table orders add column if not exists coupon_code text;
alter table order_items add column if not exists cost numeric(12,4);   -- cost per unit (ex GST) when sold

-- Works out whether a coupon applies to a basket, and how much it takes off.
-- Internal: customers reach it only through check_coupon() and place_online_order().
create or replace function coupon_eval(p_code text, p_user uuid, p_items jsonb, p_fulfilment text,
  p_lock boolean default false, p_exclude_order uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  c coupons%rowtype; v_code text := upper(trim(coalesce(p_code, '')));
  v_sub numeric := 0; v_elig numeric := 0; v_disc numeric := 0; v_free boolean := false;
  it jsonb; pr products%rowtype; v_qty int; v_line numeric;
begin
  if v_code = '' then raise exception 'Enter a coupon code'; end if;
  if p_lock then select * into c from coupons where code = v_code for update;
  else select * into c from coupons where code = v_code; end if;
  if not found or not c.active then raise exception 'This coupon code is not valid'; end if;
  if c.starts_at is not null and c.starts_at > now() then raise exception 'This coupon is not active yet'; end if;
  if c.ends_at is not null and c.ends_at < now() then raise exception 'This coupon has expired'; end if;
  if c.usage_limit is not null and (select count(*) from orders where coupon_id = c.id and status <> 'cancelled'
       and id is distinct from p_exclude_order) >= c.usage_limit then
    raise exception 'This coupon has been fully redeemed'; end if;
  if p_user is not null then
    if c.per_user_limit is not null and (select count(*) from orders where coupon_id = c.id and created_by = p_user
         and status <> 'cancelled' and id is distinct from p_exclude_order) >= c.per_user_limit then
      raise exception 'You have already used this coupon'; end if;
    if c.first_order_only and exists (select 1 from orders where created_by = p_user and status <> 'cancelled'
         and id is distinct from p_exclude_order) then
      raise exception 'This coupon is only for your first order'; end if;
  end if;

  for it in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    v_qty := (it->>'qty')::int;
    if v_qty is null or v_qty <= 0 then raise exception 'Invalid quantity'; end if;
    select * into pr from products where id = (it->>'product_id')::uuid and active;
    if not found then raise exception 'Product not found'; end if;
    v_line := pr.price * v_qty; v_sub := v_sub + v_line;
    if c.applies_to = 'all'
       or (c.applies_to = 'products' and pr.id = any(c.product_ids))
       or (c.applies_to = 'categories' and pr.category_id is not null and pr.category_id = any(c.category_ids)) then
      v_elig := v_elig + v_line;
    end if;
  end loop;
  if v_sub = 0 then raise exception 'Your cart is empty'; end if;
  if v_sub < c.min_order then
    raise exception 'Add items worth ₹% more to use this coupon', trim(to_char(c.min_order - v_sub, 'FM9999999990.00')); end if;
  if v_elig = 0 then raise exception 'This coupon does not apply to the items in your cart'; end if;

  if c.kind = 'free_delivery' then
    if p_fulfilment is distinct from 'delivery' then raise exception 'Free delivery coupons work with home delivery only'; end if;
    v_free := true;
  elsif c.kind = 'percent' then
    v_disc := round(v_elig * c.value / 100, 2);
    if c.max_discount is not null then v_disc := least(v_disc, c.max_discount); end if;
  else
    v_disc := least(c.value, v_elig);
  end if;
  v_disc := least(v_disc, v_sub);
  return jsonb_build_object('ok', true, 'coupon_id', c.id, 'code', c.code, 'kind', c.kind, 'description', c.description,
    'discount', v_disc, 'free_delivery', v_free, 'subtotal', v_sub, 'eligible', v_elig);
end $$;

-- What the shop window calls to preview a coupon. Returns ok=false plus a plain message instead of failing.
create or replace function check_coupon(p_code text, p_items jsonb, p_fulfilment text default 'delivery') returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  return coupon_eval(p_code, auth.uid(), p_items, p_fulfilment);
exception when others then
  return jsonb_build_object('ok', false, 'message', sqlerrm);
end $$;

-- Offers the admin chose to show to customers (code and terms only)
create or replace function list_public_coupons() returns table (code text, description text, kind text, value numeric,
  max_discount numeric, min_order numeric, ends_at timestamptz)
language sql stable security definer set search_path = public as $$
  select c.code, c.description, c.kind, c.value, c.max_discount, c.min_order, c.ends_at
  from coupons c
  where c.active and c.is_public and (c.starts_at is null or c.starts_at <= now()) and (c.ends_at is null or c.ends_at >= now())
    and (c.usage_limit is null or (select count(*) from orders o where o.coupon_id = c.id and o.status <> 'cancelled') < c.usage_limit)
  order by c.created_at desc;
$$;

-- Online order, now with an optional coupon. (Replaces the earlier 8-argument version.)
drop function if exists place_online_order(jsonb,text,text,text,text,text,text,text);
create or replace function place_online_order(p_items jsonb, p_name text, p_phone text, p_address text,
  p_pincode text, p_fulfilment text, p_payment text, p_note text, p_coupon text default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_outlet uuid := online_outlet_id(); v_cust uuid; v_order uuid; v_sub numeric(12,2);
  v_charge numeric(12,2) := 0; v_state text; v_pins jsonb; v_cp jsonb; v_disc numeric(12,2) := 0;
  v_min numeric := coalesce((select (value #>> '{}')::numeric from settings where key = 'min_order'), 0);
  v_fee numeric := coalesce((select (value #>> '{}')::numeric from settings where key = 'delivery_charge'), 0);
  v_free numeric := coalesce((select (value #>> '{}')::numeric from settings where key = 'free_delivery_above'), 0);
begin
  if auth.uid() is null then raise exception 'Please sign in to place an order'; end if;
  if p_payment not in ('cod','razorpay') then raise exception 'Choose a payment method'; end if;
  if p_payment = 'cod' and not coalesce((select (value #>> '{}')::boolean from settings where key = 'cod_enabled'), true) then
    raise exception 'Cash on delivery is not available'; end if;
  if p_payment = 'razorpay' and not coalesce((select (value #>> '{}')::boolean from settings where key = 'razorpay_enabled'), false) then
    raise exception 'Online payment is not available'; end if;
  perform release_unpaid();
  if p_fulfilment not in ('delivery','pickup') then raise exception 'Choose delivery or pickup'; end if;
  if coalesce(trim(p_name), '') = '' or coalesce(trim(p_phone), '') = '' then raise exception 'Name and phone are required'; end if;
  if p_fulfilment = 'delivery' then
    if coalesce(trim(p_address), '') = '' then raise exception 'Delivery address is required'; end if;
    select value into v_pins from settings where key = 'delivery_pincodes';
    if v_pins is not null and jsonb_array_length(v_pins) > 0 and not (v_pins ? trim(coalesce(p_pincode, ''))) then
      raise exception 'Sorry, we do not deliver to this pincode yet'; end if;
  end if;
  v_state := coalesce((select value #>> '{}' from settings where key = 'shop_state'), 'Maharashtra');

  select id into v_cust from customers where user_id = auth.uid() limit 1;
  if v_cust is null then
    insert into customers (name, phone, kind, state, address, user_id)
    values (trim(p_name), trim(p_phone), 'URD', v_state, nullif(trim(p_address), ''), auth.uid()) returning id into v_cust;
  else
    update customers set name = trim(p_name), phone = trim(p_phone), address = coalesce(nullif(trim(p_address), ''), address) where id = v_cust;
  end if;

  perform set_config('app.online_order', '1', true);
  v_order := place_order(v_outlet, v_cust, 'online', p_payment, null, 0, p_items);
  select subtotal into v_sub from orders where id = v_order;
  if v_sub < v_min then raise exception 'Minimum order value is %', v_min; end if;
  if p_fulfilment = 'delivery' and (v_free <= 0 or v_sub < v_free) then v_charge := v_fee; end if;

  if nullif(trim(coalesce(p_coupon, '')), '') is not null then
    v_cp := coupon_eval(p_coupon, auth.uid(), p_items, p_fulfilment, true, v_order);
    v_disc := (v_cp->>'discount')::numeric;
    if (v_cp->>'free_delivery')::boolean then v_charge := 0; end if;
    update orders set discount = v_disc, total = v_sub - v_disc,
      coupon_id = (v_cp->>'coupon_id')::uuid, coupon_code = v_cp->>'code' where id = v_order;
  end if;
  if p_payment = 'razorpay' and (v_sub - v_disc + v_charge) <= 0 then
    raise exception 'This order is free, so choose cash on delivery'; end if;

  update orders set fulfilment = p_fulfilment, delivery_charge = v_charge, delivery_address = nullif(trim(p_address), ''),
    delivery_pincode = nullif(trim(p_pincode), ''), delivery_phone = trim(p_phone), delivery_name = trim(p_name), note = nullif(trim(p_note), '')
  where id = v_order;
  return v_order;
end $$;

-- Customer cancels their own order while it is still "placed" (not yet packed). Paid online orders go through the shop.
create or replace function cancel_my_order(p_order uuid) returns void
language plpgsql security definer set search_path = public as $$
declare o orders%rowtype; it order_items%rowtype;
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  select * into o from orders where id = p_order and created_by = auth.uid() and source = 'online' for update;
  if not found then raise exception 'Order not found'; end if;
  if o.status = 'cancelled' then raise exception 'Already cancelled'; end if;
  if o.status <> 'placed' then raise exception 'This order is already being prepared. Please contact the shop.'; end if;
  if o.payment_mode = 'razorpay' and o.paid then
    raise exception 'This order was paid online. Please contact the shop so your refund can be issued.'; end if;
  for it in select * from order_items where order_id = p_order loop
    insert into stock (product_id, outlet_id, qty) values (it.product_id, o.outlet_id, it.qty)
      on conflict (product_id, outlet_id) do update set qty = stock.qty + excluded.qty;
    insert into stock_moves (product_id, outlet_id, change, reason, ref_id, by_user)
      values (it.product_id, o.outlet_id, it.qty, 'cancel', p_order, auth.uid());
  end loop;
  update orders set status = 'cancelled', cancel_reason = 'Cancelled by customer', cancelled_at = now() where id = p_order;
end $$;

-- Banners can sit at the top of the home page or just above the footer
alter table banners add column if not exists position text not null default 'top';
alter table banners drop constraint if exists banners_position_chk;
alter table banners add constraint banners_position_chk check (position in ('top','bottom'));

revoke execute on function coupon_eval(text,uuid,jsonb,text,boolean,uuid) from public, anon, authenticated;
revoke execute on function check_coupon(text,jsonb,text) from public;
grant execute on function check_coupon(text,jsonb,text) to anon, authenticated;
revoke execute on function list_public_coupons() from public;
grant execute on function list_public_coupons() to anon, authenticated;
revoke execute on function place_online_order(jsonb,text,text,text,text,text,text,text,text) from public, anon;
grant execute on function place_online_order(jsonb,text,text,text,text,text,text,text,text) to authenticated;
revoke execute on function cancel_my_order(uuid) from public, anon;
grant execute on function cancel_my_order(uuid) to authenticated;


-- =====================================================================
-- Step 12: proper purchase entry (GST, discount, freight), weighted-average cost,
-- purchase register, margin report and GST summary
-- =====================================================================
alter table suppliers add column if not exists state text;
alter table purchases add column if not exists taxable numeric(12,2) not null default 0;
alter table purchases add column if not exists cgst numeric(12,2) not null default 0;
alter table purchases add column if not exists sgst numeric(12,2) not null default 0;
alter table purchases add column if not exists igst numeric(12,2) not null default 0;
alter table purchases add column if not exists other_charges numeric(12,2) not null default 0;
alter table purchases add column if not exists round_off numeric(12,2) not null default 0;
alter table purchases add column if not exists interstate boolean not null default false;
alter table purchases add column if not exists tax_inclusive boolean not null default false;
alter table purchases add column if not exists notes text;
alter table purchase_items alter column cost type numeric(12,4);
alter table purchase_items add column if not exists rate numeric(12,4);
alter table purchase_items add column if not exists discount_pct numeric(5,2) not null default 0;
alter table purchase_items add column if not exists taxable numeric(12,2);
alter table purchase_items add column if not exists gst_amount numeric(12,2);
alter table purchase_items add column if not exists cost_before numeric(12,4);
alter table purchase_items add column if not exists cost_after numeric(12,4);
alter table product_costs alter column cost type numeric(12,4);
alter table product_costs add column if not exists last_cost numeric(12,4);

-- Older purchases had no tax breakdown: treat their amount as taxable value so reports still add up.
update purchases set taxable = total where taxable = 0 and total > 0 and cgst = 0 and sgst = 0 and igst = 0;
update purchase_items set taxable = line_total, gst_amount = 0, rate = cost where taxable is null;

-- Purchase bill entry. Per line: rate, discount %, GST %. Computes taxable value, CGST/SGST or IGST,
-- freight/other charges and round-off. Stock goes up; product cost becomes the weighted average of the
-- stock on hand and this purchase (landed cost, ex GST). Optional sell_price / mrp per line update the product.
drop function if exists create_purchase(uuid,uuid,text,date,numeric,uuid,jsonb);
create or replace function create_purchase(p_supplier uuid, p_outlet uuid, p_invoice_no text, p_invoice_date date,
  p_paid numeric, p_po uuid, p_items jsonb,
  p_other_charges numeric default 0, p_tax_inclusive boolean default false, p_interstate boolean default null,
  p_notes text default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := gen_random_uuid(); it jsonb; pr products%rowtype; pi purchase_items%rowtype;
  v_qty int; v_rate numeric; v_disc numeric; v_gst numeric; v_gross numeric; v_tax numeric(12,2); v_gstamt numeric(12,2);
  v_taxable numeric(12,2) := 0; v_gsttot numeric(12,2) := 0; v_other numeric(12,2) := coalesce(p_other_charges, 0);
  v_raw numeric; v_total numeric(12,2); v_cgst numeric(12,2) := 0; v_sgst numeric(12,2) := 0; v_igst numeric(12,2) := 0;
  v_shop_state text; v_sup_state text; v_inter boolean;
  v_oldq numeric; v_oldc numeric; v_land numeric; v_new numeric;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  if p_items is null or jsonb_array_length(p_items) = 0 then raise exception 'Add at least one item'; end if;
  if coalesce(p_paid, 0) < 0 then raise exception 'Paid amount cannot be negative'; end if;
  if v_other < 0 then raise exception 'Other charges cannot be negative'; end if;
  v_shop_state := coalesce((select value #>> '{}' from settings where key = 'shop_state'), '');
  select state into v_sup_state from suppliers where id = p_supplier;
  v_inter := coalesce(p_interstate, coalesce(trim(v_sup_state), '') <> '' and lower(trim(v_sup_state)) <> lower(trim(v_shop_state)));

  insert into purchases (id, entry_no, supplier_id, outlet_id, invoice_no, invoice_date, po_id, created_by, interstate, tax_inclusive, notes)
  values (v_id, 'PU' || to_char(now(),'YY') || lpad(nextval('purchase_seq')::text, 5, '0'), p_supplier, p_outlet,
          nullif(trim(p_invoice_no), ''), coalesce(p_invoice_date, current_date), p_po, auth.uid(), v_inter, coalesce(p_tax_inclusive, false),
          nullif(trim(p_notes), ''));

  -- pass 1: tax per line
  for it in select * from jsonb_array_elements(p_items) loop
    v_qty := (it->>'qty')::int;
    v_rate := coalesce(it->>'rate', it->>'cost')::numeric;
    v_disc := coalesce((it->>'discount_pct')::numeric, 0);
    if v_qty is null or v_qty <= 0 or v_rate is null or v_rate < 0 then raise exception 'Invalid quantity or rate'; end if;
    if v_disc < 0 or v_disc > 100 then raise exception 'Discount must be between 0 and 100'; end if;
    select * into pr from products where id = (it->>'product_id')::uuid;
    if not found then raise exception 'Product not found'; end if;
    v_gst := coalesce((it->>'gst_rate')::numeric, pr.gst_rate);
    if v_gst < 0 or v_gst > 100 then raise exception 'GST rate must be between 0 and 100'; end if;
    v_gross := v_qty * v_rate * (1 - v_disc / 100);
    if coalesce(p_tax_inclusive, false) then
      v_tax := round(v_gross / (1 + v_gst / 100), 2); v_gstamt := round(v_gross - v_tax, 2);
    else
      v_tax := round(v_gross, 2); v_gstamt := round(v_tax * v_gst / 100, 2);
    end if;
    v_taxable := v_taxable + v_tax; v_gsttot := v_gsttot + v_gstamt;
    insert into purchase_items (purchase_id, product_id, name, qty, rate, discount_pct, cost, gst_rate, taxable, gst_amount, line_total)
      values (v_id, pr.id, pr.name, v_qty, v_rate, v_disc, round(v_tax / v_qty, 4), v_gst, v_tax, v_gstamt, v_tax + v_gstamt);
    if (it->>'sell_price') is not null and (it->>'sell_price')::numeric >= 0 then
      update products set price = (it->>'sell_price')::numeric where id = pr.id; end if;
    if (it->>'mrp') is not null and (it->>'mrp')::numeric >= 0 then
      update products set mrp = (it->>'mrp')::numeric where id = pr.id; end if;
  end loop;

  -- pass 2: landed cost (freight shared by taxable value), stock, weighted-average cost
  for pi in select * from purchase_items where purchase_id = v_id order by id loop
    v_land := round((pi.taxable + case when v_taxable > 0 then v_other * pi.taxable / v_taxable else 0 end) / pi.qty, 4);
    select coalesce(sum(qty), 0) into v_oldq from stock where product_id = pi.product_id;
    select cost into v_oldc from product_costs where product_id = pi.product_id;
    if v_oldc is null or v_oldq <= 0 then v_new := v_land;
    else v_new := round((v_oldq * v_oldc + pi.qty * v_land) / (v_oldq + pi.qty), 4); end if;
    update purchase_items set cost = v_land, cost_before = v_oldc, cost_after = v_new where id = pi.id;
    insert into stock (product_id, outlet_id, qty) values (pi.product_id, p_outlet, pi.qty)
      on conflict (product_id, outlet_id) do update set qty = stock.qty + excluded.qty;
    insert into stock_moves (product_id, outlet_id, change, reason, ref_id, by_user)
      values (pi.product_id, p_outlet, pi.qty, 'purchase', v_id, auth.uid());
    insert into product_costs (product_id, cost, last_cost) values (pi.product_id, v_new, v_land)
      on conflict (product_id) do update set cost = excluded.cost, last_cost = excluded.last_cost;
    if p_po is not null then
      update po_items set received_qty = received_qty + pi.qty where po_id = p_po and product_id = pi.product_id;
    end if;
  end loop;

  if v_inter then v_igst := v_gsttot;
  else v_cgst := round(v_gsttot / 2, 2); v_sgst := v_gsttot - v_cgst; end if;
  v_raw := v_taxable + v_gsttot + v_other;
  v_total := round(v_raw, 0);
  update purchases set taxable = v_taxable, cgst = v_cgst, sgst = v_sgst, igst = v_igst, other_charges = v_other,
    round_off = v_total - v_raw, total = v_total, paid_amount = least(coalesce(p_paid, 0), v_total) where id = v_id;
  if p_po is not null then
    update purchase_orders set status = case when exists (select 1 from po_items where po_id = p_po and received_qty < qty)
      then 'partial' else 'received' end where id = p_po and status <> 'cancelled';
  end if;
  return v_id;
end $$;

-- Cancel purchase: reverses stock (refuses if already sold) and puts the previous cost back when nothing has changed it since
create or replace function cancel_purchase(p_purchase uuid, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare pu purchases%rowtype; it purchase_items%rowtype; v_rows int;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Reason required'; end if;
  select * into pu from purchases where id = p_purchase for update;
  if not found then raise exception 'Purchase not found'; end if;
  if pu.status = 'cancelled' then raise exception 'Already cancelled'; end if;
  for it in select * from purchase_items where purchase_id = p_purchase loop
    update stock set qty = qty - it.qty where product_id = it.product_id and outlet_id = pu.outlet_id and qty >= it.qty;
    get diagnostics v_rows = row_count;
    if v_rows = 0 then raise exception 'Cannot cancel: stock of % has already been sold or adjusted', it.name; end if;
    insert into stock_moves (product_id, outlet_id, change, reason, ref_id, by_user)
      values (it.product_id, pu.outlet_id, -it.qty, 'purchase_cancel', p_purchase, auth.uid());
    if it.cost_after is not null then
      update product_costs set cost = coalesce(it.cost_before, 0) where product_id = it.product_id and cost = it.cost_after;
    end if;
    if pu.po_id is not null then
      update po_items set received_qty = greatest(0, received_qty - it.qty) where po_id = pu.po_id and product_id = it.product_id;
    end if;
  end loop;
  if pu.po_id is not null then
    update purchase_orders set status = case when exists (select 1 from po_items where po_id = pu.po_id and received_qty > 0)
      then 'partial' else 'sent' end where id = pu.po_id and status in ('received','partial');
  end if;
  update purchases set status = 'cancelled', cancel_reason = p_reason, cancelled_at = now() where id = p_purchase;
end $$;

-- Purchase register totals for a date range (invoice date): taxable, GST by type and rate, by supplier
create or replace function report_purchases(p_from date, p_to date, p_supplier uuid default null, p_outlet uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  with pu as (
    select p.*, coalesce(s.name, 'No supplier') as sname from purchases p left join suppliers s on s.id = p.supplier_id
    where p.status = 'received' and p.invoice_date between p_from and p_to
      and (p_supplier is null or p.supplier_id = p_supplier) and (p_outlet is null or p.outlet_id = p_outlet)
  )
  select jsonb_build_object(
    'entries', (select count(*) from pu),
    'taxable', coalesce((select sum(taxable) from pu), 0),
    'cgst', coalesce((select sum(cgst) from pu), 0), 'sgst', coalesce((select sum(sgst) from pu), 0), 'igst', coalesce((select sum(igst) from pu), 0),
    'gst', coalesce((select sum(cgst + sgst + igst) from pu), 0),
    'other_charges', coalesce((select sum(other_charges) from pu), 0), 'round_off', coalesce((select sum(round_off) from pu), 0),
    'total', coalesce((select sum(total) from pu), 0), 'paid', coalesce((select sum(paid_amount) from pu), 0),
    'due', coalesce((select sum(total - paid_amount) from pu), 0),
    'by_rate', coalesce((select jsonb_agg(jsonb_build_object('rate', x.gst_rate, 'taxable', x.t, 'gst', x.g) order by x.gst_rate)
        from (select pi.gst_rate, sum(coalesce(pi.taxable, pi.line_total)) t, sum(coalesce(pi.gst_amount, 0)) g
              from purchase_items pi join pu on pu.id = pi.purchase_id group by pi.gst_rate) x), '[]'::jsonb),
    'by_supplier', coalesce((select jsonb_agg(jsonb_build_object('k', x.sname, 'entries', x.n, 'taxable', x.t, 'gst', x.g, 'total', x.tot, 'due', x.d) order by x.tot desc)
        from (select sname, count(*) n, sum(taxable) t, sum(cgst + sgst + igst) g, sum(total) tot, sum(total - paid_amount) d from pu group by sname) x), '[]'::jsonb)
  ) into r;
  return r;
end $$;

-- Margin report for a date range: sales (ex GST, after discounts and coupons) against cost of goods sold
create or replace function report_margin(p_from date, p_to date, p_outlet uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  with live as (
    select * from orders where status <> 'cancelled' and (p_outlet is null or outlet_id = p_outlet)
      and (created_at at time zone 'Asia/Kolkata')::date between p_from and p_to
  ), li as (
    select oi.product_id, oi.name, oi.qty,
           oi.line_total * (case when l.subtotal > 0 then l.total / l.subtotal else 1 end) / (1 + oi.gst_rate / 100) as sales,
           oi.qty * coalesce(oi.cost, pc.cost, 0) as cogs
    from order_items oi join live l on l.id = oi.order_id left join product_costs pc on pc.product_id = oi.product_id
  ), byp as (
    select li.product_id, max(li.name) as name, sum(li.qty) q, sum(li.sales) s, sum(li.cogs) c from li group by li.product_id
  )
  select jsonb_build_object(
    'orders', (select count(*) from live),
    'units', coalesce((select sum(qty) from li), 0),
    'sales', coalesce((select sum(sales) from li), 0),
    'cogs', coalesce((select sum(cogs) from li), 0),
    'profit', coalesce((select sum(sales - cogs) from li), 0),
    'margin_pct', coalesce((select case when sum(sales) > 0 then round(sum(sales - cogs) / sum(sales) * 100, 2) end from li), 0),
    'discount_given', coalesce((select sum(discount) from live), 0),
    'coupon_discount', coalesce((select sum(discount) from live where coupon_id is not null), 0),
    'by_product', coalesce((select jsonb_agg(jsonb_build_object('k', b.name, 'sku', p.sku, 'qty', b.q, 'sales', b.s, 'cogs', b.c, 'profit', b.s - b.c,
          'margin_pct', case when b.s > 0 then round((b.s - b.c) / b.s * 100, 2) end) order by b.s - b.c desc)
        from byp b left join products p on p.id = b.product_id), '[]'::jsonb),
    'by_category', coalesce((select jsonb_agg(jsonb_build_object('k', coalesce(c.name, 'Uncategorised'), 'sales', x.s, 'cogs', x.c, 'profit', x.s - x.c,
          'margin_pct', case when x.s > 0 then round((x.s - x.c) / x.s * 100, 2) end) order by x.s - x.c desc)
        from (select p.category_id, sum(b.s) s, sum(b.c) c from byp b left join products p on p.id = b.product_id group by p.category_id) x
        left join categories c on c.id = x.category_id), '[]'::jsonb)
  ) into r;
  return r;
end $$;

-- GST summary: tax collected on sales (output) against tax paid on purchases (input), by rate. Delivery charges are not included.
create or replace function report_gst(p_from date, p_to date, p_outlet uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  with s as (
    select oi.gst_rate as rate,
           sum(oi.line_total * (case when o.subtotal > 0 then o.total / o.subtotal else 1 end) / (1 + oi.gst_rate / 100)) as taxable,
           sum(oi.line_total * (case when o.subtotal > 0 then o.total / o.subtotal else 1 end)
               - oi.line_total * (case when o.subtotal > 0 then o.total / o.subtotal else 1 end) / (1 + oi.gst_rate / 100)) as gst
    from order_items oi join orders o on o.id = oi.order_id
    where o.status <> 'cancelled' and (p_outlet is null or o.outlet_id = p_outlet)
      and (o.created_at at time zone 'Asia/Kolkata')::date between p_from and p_to
    group by oi.gst_rate
  ), p as (
    select pi.gst_rate as rate, sum(coalesce(pi.taxable, pi.line_total)) as taxable, sum(coalesce(pi.gst_amount, 0)) as gst
    from purchase_items pi join purchases pu on pu.id = pi.purchase_id
    where pu.status = 'received' and pu.invoice_date between p_from and p_to and (p_outlet is null or pu.outlet_id = p_outlet)
    group by pi.gst_rate
  ), j as (
    select coalesce(s.rate, p.rate) as rate, coalesce(s.taxable, 0) st, coalesce(s.gst, 0) sg, coalesce(p.taxable, 0) pt, coalesce(p.gst, 0) pg
    from s full join p on p.rate = s.rate
  )
  select jsonb_build_object(
    'sales_taxable', coalesce((select sum(st) from j), 0), 'sales_gst', coalesce((select sum(sg) from j), 0),
    'purchase_taxable', coalesce((select sum(pt) from j), 0), 'purchase_gst', coalesce((select sum(pg) from j), 0),
    'net_payable', coalesce((select sum(sg - pg) from j), 0),
    'by_rate', coalesce((select jsonb_agg(jsonb_build_object('rate', rate, 'sales_taxable', st, 'sales_gst', sg, 'purchase_taxable', pt, 'purchase_gst', pg) order by rate) from j), '[]'::jsonb)
  ) into r;
  return r;
end $$;

revoke execute on function create_purchase(uuid,uuid,text,date,numeric,uuid,jsonb,numeric,boolean,boolean,text) from public, anon;
grant execute on function create_purchase(uuid,uuid,text,date,numeric,uuid,jsonb,numeric,boolean,boolean,text) to authenticated;
revoke execute on function cancel_purchase(uuid,text) from public, anon;
grant execute on function cancel_purchase(uuid,text) to authenticated;
revoke execute on function report_purchases(date,date,uuid,uuid) from public, anon;
grant execute on function report_purchases(date,date,uuid,uuid) to authenticated;
revoke execute on function report_margin(date,date,uuid) from public, anon;
grant execute on function report_margin(date,date,uuid) to authenticated;
revoke execute on function report_gst(date,date,uuid) from public, anon;
grant execute on function report_gst(date,date,uuid) to authenticated;

-- Table access for the new tables (RLS still decides who sees which rows)
grant select on all tables in schema public to anon, authenticated;
grant insert, update, delete on all tables in schema public to authenticated;


-- =====================================================================
-- Step 13: product unit (1 kg, 500 ml...), category images, banner timing, delivery time text
-- =====================================================================
alter table products add column if not exists unit text;
alter table categories add column if not exists image_url text;
insert into settings (key, value) values
  ('banner_interval', to_jsonb(5)),
  ('delivery_eta', to_jsonb(''::text))
on conflict (key) do nothing;
-- If the brand colour was never changed from the old default, move to the new green
update settings set value = to_jsonb('#0c831f'::text) where key = 'brand_color' and value = to_jsonb('#4f46e5'::text);


-- =====================================================================
-- Step 14: customer credit (receivables), expenses, net profit
-- Safe to run again.
-- =====================================================================
create table if not exists order_payments (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references orders(id) on delete cascade,
  amount numeric(12,2) not null check (amount > 0),
  mode text not null default 'cash' check (mode in ('cash','upi','card','bank')),
  note text,
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now()
);
create index if not exists order_payments_order_idx on order_payments(order_id);
alter table order_payments enable row level security;
drop policy if exists order_payments_admin on order_payments;
create policy order_payments_admin on order_payments for select using (is_admin());

create table if not exists expenses (
  id uuid primary key default gen_random_uuid(),
  spent_on date not null default current_date,
  category text not null check (length(trim(category)) > 0),
  amount numeric(12,2) not null check (amount > 0),
  note text,
  outlet_id uuid references outlets(id),
  created_by uuid references auth.users(id) default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists expenses_date_idx on expenses(spent_on desc);
alter table expenses enable row level security;
drop policy if exists expenses_admin on expenses;
create policy expenses_admin on expenses for all using (is_admin()) with check (is_admin());

-- Receive money against a credit (udhaar) bill. Part payments allowed; the bill is marked paid when fully covered.
create or replace function record_order_payment(p_order uuid, p_amount numeric, p_mode text default 'cash', p_note text default null)
returns numeric language plpgsql security definer set search_path = public as $$
declare o orders%rowtype; v_paid numeric; v_pay numeric; v_due numeric;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  if coalesce(p_amount, 0) <= 0 then raise exception 'Enter an amount above zero'; end if;
  if p_mode not in ('cash','upi','card','bank') then raise exception 'Choose how the money was received'; end if;
  select * into o from orders where id = p_order for update;
  if not found then raise exception 'Order not found'; end if;
  if o.status = 'cancelled' then raise exception 'This order is cancelled'; end if;
  if o.payment_mode <> 'credit' then raise exception 'Only credit bills take later payments'; end if;
  v_pay := o.total + o.delivery_charge;
  select coalesce(sum(amount), 0) into v_paid from order_payments where order_id = p_order;
  v_due := v_pay - v_paid;
  if p_amount > v_due + 0.001 then raise exception 'Amount is more than the due ₹%', trim(to_char(v_due, 'FM9999999990.00')); end if;
  insert into order_payments (order_id, amount, mode, note, created_by) values (p_order, p_amount, p_mode, nullif(trim(p_note), ''), auth.uid());
  if v_paid + p_amount >= v_pay - 0.001 then update orders set paid = true where id = p_order; end if;
  return round(v_due - p_amount, 2);
end $$;

-- helper used below: calendar date in India time
create or replace function o_date(t timestamptz) returns date language sql immutable as $$ select (t at time zone 'Asia/Kolkata')::date $$;

-- Money customers still owe on credit bills, with ageing and per-customer totals
create or replace function report_receivables(p_outlet uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  with b as (
    select o.id, o.bill_no, o.created_at, o.credit_days, o.outlet_id, coalesce(c.name, 'Walk-in') as cname, c.phone,
           (o.total + o.delivery_charge) as payable,
           coalesce((select sum(amount) from order_payments p where p.order_id = o.id), 0) as paid
    from orders o left join customers c on c.id = o.customer_id
    where o.payment_mode = 'credit' and o.status <> 'cancelled' and (p_outlet is null or o.outlet_id = p_outlet)
  ), d as (
    select *, payable - paid as due,
      ((o_date(created_at) + coalesce(credit_days, 0)))::date as due_date
    from b
  ), o as (select *, greatest(0, (current_date - due_date)) as overdue_days from d where due > 0.004)
  select jsonb_build_object(
    'total_due', coalesce((select sum(due) from o), 0),
    'overdue', coalesce((select sum(due) from o where overdue_days > 0), 0),
    'bills', (select count(*) from o),
    'ageing', jsonb_build_object(
      'not_due', coalesce((select sum(due) from o where overdue_days = 0), 0),
      'd1_30', coalesce((select sum(due) from o where overdue_days between 1 and 30), 0),
      'd31_60', coalesce((select sum(due) from o where overdue_days between 31 and 60), 0),
      'd60_plus', coalesce((select sum(due) from o where overdue_days > 60), 0)),
    'by_customer', coalesce((select jsonb_agg(jsonb_build_object('k', x.cname, 'phone', x.phone, 'bills', x.n, 'due', x.d, 'overdue', x.ov) order by x.d desc)
        from (select cname, max(phone) phone, count(*) n, sum(due) d, sum(case when overdue_days > 0 then due else 0 end) ov from o group by cname) x), '[]'::jsonb),
    'items', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'bill_no', bill_no, 'customer', cname, 'phone', phone, 'date', created_at, 'due_date', due_date,
          'payable', payable, 'paid', paid, 'due', due, 'overdue_days', overdue_days) order by overdue_days desc, created_at) from o), '[]'::jsonb)
  ) into r;
  return r;
end $$;

-- Profit and loss: margin report plus expenses
create or replace function report_pnl(p_from date, p_to date, p_outlet uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare m jsonb; v_exp numeric;
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  m := report_margin(p_from, p_to, p_outlet);
  select coalesce(sum(amount), 0) into v_exp from expenses
    where spent_on between p_from and p_to and (p_outlet is null or outlet_id is null or outlet_id = p_outlet);
  return jsonb_build_object(
    'sales', m->'sales', 'cogs', m->'cogs', 'gross_profit', m->'profit', 'margin_pct', m->'margin_pct',
    'expenses', v_exp, 'net_profit', (m->>'profit')::numeric - v_exp,
    'net_margin_pct', case when (m->>'sales')::numeric > 0 then round(((m->>'profit')::numeric - v_exp) / (m->>'sales')::numeric * 100, 2) else 0 end,
    'by_category', coalesce((select jsonb_agg(jsonb_build_object('k', category, 'amount', a) order by a desc)
        from (select category, sum(amount) a from expenses where spent_on between p_from and p_to
              and (p_outlet is null or outlet_id is null or outlet_id = p_outlet) group by category) x), '[]'::jsonb));
end $$;

revoke execute on function record_order_payment(uuid,numeric,text,text) from public, anon;
grant execute on function record_order_payment(uuid,numeric,text,text) to authenticated;
revoke execute on function report_receivables(uuid) from public, anon;
grant execute on function report_receivables(uuid) to authenticated;
revoke execute on function report_pnl(date,date,uuid) from public, anon;
grant execute on function report_pnl(date,date,uuid) to authenticated;
revoke execute on function o_date(timestamptz) from public, anon;
grant execute on function o_date(timestamptz) to authenticated;
grant select on all tables in schema public to anon, authenticated;
grant insert, update, delete on all tables in schema public to authenticated;


-- =====================================================================
-- Customers list for the admin Customers page: orders and spend per customer, searchable, paged
-- =====================================================================
drop function if exists admin_customers(text,int,int);
create or replace function admin_customers(p_search text default null, p_limit int default 50, p_offset int default 0)
returns table (id uuid, name text, phone text, address text, orders bigint, spent numeric, last_order timestamptz, total_count bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  return query
  with c as (
    select cu.id, cu.name, cu.phone, cu.address,
           (select count(*) from orders o where o.customer_id = cu.id and o.status <> 'cancelled') as n,
           (select coalesce(sum(o.total + o.delivery_charge), 0) from orders o where o.customer_id = cu.id and o.status <> 'cancelled') as s,
           (select max(o.created_at) from orders o where o.customer_id = cu.id and o.status <> 'cancelled') as last_o
    from customers cu
    where p_search is null or cu.name ilike '%' || trim(p_search) || '%' or coalesce(cu.phone, '') ilike '%' || trim(p_search) || '%'
  )
  select c.id, c.name, c.phone, c.address, c.n, c.s, c.last_o, count(*) over ()
  from c order by c.last_o desc nulls last, c.name
  limit greatest(1, least(coalesce(p_limit, 50), 200)) offset greatest(0, coalesce(p_offset, 0));
end $$;
revoke execute on function admin_customers(text,int,int) from public, anon;
grant execute on function admin_customers(text,int,int) to authenticated;

-- make Supabase's API pick up new and changed functions immediately
notify pgrst, 'reload schema';
