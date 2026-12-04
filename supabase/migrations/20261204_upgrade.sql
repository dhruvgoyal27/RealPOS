-- RealPOS upgrade. Apply to existing database once; repeat-safe. No table drops.
begin;
alter table products add column if not exists brand text, add column if not exists manufacturer text, add column if not exists image_urls text[] not null default '{}', add column if not exists delivery_minutes int check(delivery_minutes > 0), add column if not exists return_days int not null default 0 check(return_days >= 0), add column if not exists exchange_days int not null default 0 check(exchange_days >= 0), add column if not exists replacement_days int not null default 0 check(replacement_days >= 0), add column if not exists recommended_ids uuid[] not null default '{}', add column if not exists pos_price numeric(12,2) check(pos_price >= 0), add column if not exists salesman_price numeric(12,2) check(salesman_price >= 0);
alter table customers add column if not exists archived boolean not null default false;
alter table orders add column if not exists delivery_lat double precision, add column if not exists delivery_lng double precision, add column if not exists invoice_gstin text, add column if not exists invoice_name text, add column if not exists invoice_state text, add column if not exists refund_required boolean not null default false;
alter table order_items add column if not exists delivered_qty int not null default 0 check(delivered_qty >= 0 and delivered_qty <= qty), add column if not exists return_days int not null default 0, add column if not exists exchange_days int not null default 0, add column if not exists replacement_days int not null default 0;
create table if not exists customer_addresses(id uuid primary key default gen_random_uuid(), user_id uuid not null default auth.uid() references auth.users(id) on delete cascade, label text not null, recipient text not null, phone text not null check(phone ~ '^[0-9]{10}$'), address text not null, pincode text not null check(pincode ~ '^[0-9]{6}$'), lat double precision not null check(lat between -90 and 90), lng double precision not null check(lng between -180 and 180), created_at timestamptz not null default now());
create table if not exists wishlists(user_id uuid not null default auth.uid() references auth.users(id) on delete cascade, product_id uuid not null references products(id) on delete cascade, created_at timestamptz not null default now(), primary key(user_id,product_id));
create table if not exists customer_preferences(user_id uuid primary key default auth.uid() references auth.users(id) on delete cascade, gstin text check(gstin is null or gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$'), business_name text, billing_state text, payment_preference text check(payment_preference in ('cod','upi','card','netbanking','wallet')), default_address uuid references customer_addresses(id) on delete set null);
create table if not exists service_requests(id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users(id), order_id uuid references orders(id), item_id uuid references order_items(id), kind text not null check(kind in ('return','exchange','replacement','help','delete_account')), reason text not null, status text not null default 'open' check(status in ('open','reviewing','resolved','rejected')), created_at timestamptz not null default now());
create table if not exists delivery_events(id uuid primary key default gen_random_uuid(), order_id uuid not null references orders(id), actor uuid references auth.users(id), event text not null, detail jsonb, created_at timestamptz not null default now());
do $$ declare t text; begin foreach t in array array['customer_addresses','wishlists','customer_preferences'] loop execute format('alter table %I enable row level security',t); execute format('drop policy if exists owner_access on %I',t); execute format('create policy owner_access on %I for all to authenticated using(user_id=auth.uid()) with check(user_id=auth.uid())',t); execute format('grant select,insert,update,delete on %I to authenticated',t); end loop; end $$;
alter table service_requests enable row level security;
drop policy if exists request_read on service_requests; create policy request_read on service_requests for select to authenticated using(user_id=auth.uid() or is_admin());
drop policy if exists request_admin on service_requests; create policy request_admin on service_requests for update to authenticated using(is_admin()) with check(is_admin());
grant select,update on service_requests to authenticated;
alter table delivery_events enable row level security;
drop policy if exists event_read on delivery_events; create policy event_read on delivery_events for select to authenticated using(exists(select 1 from orders o where o.id=order_id and (o.created_by=auth.uid() or coalesce(o.assigned_to=auth.uid(),false) or is_admin())));
grant select on delivery_events to authenticated;
create or replace function update_my_profile(p_name text,p_phone text) returns void language plpgsql security definer set search_path=public as $$ begin
 if not exists(select 1 from profiles where id=auth.uid() and active) or coalesce(trim(p_name),'')='' or p_phone !~ '^[0-9]{10}$' then raise exception 'Valid name and mobile required'; end if;
 update profiles set full_name=trim(p_name),phone=p_phone where id=auth.uid();
end $$;
create or replace function my_previous_products() returns table(product_id uuid) language sql stable security definer set search_path=public as $$ select distinct i.product_id from order_items i join orders o on o.id=i.order_id where o.created_by=auth.uid() and o.source='online' and o.status<>'cancelled' $$;
create or replace function request_service(p_kind text,p_reason text,p_order uuid default null,p_item uuid default null) returns uuid language plpgsql security definer set search_path=public as $$ declare o orders%rowtype; i order_items%rowtype; days int; rid uuid; begin
 if not exists(select 1 from profiles where id=auth.uid() and active) or coalesce(trim(p_reason),'')='' then raise exception 'Sign in and provide a reason'; end if;
 if p_kind not in ('help','delete_account','return','exchange','replacement') then raise exception 'Invalid request'; end if;
 if p_order is not null then select * into o from orders where id=p_order and created_by=auth.uid(); if not found then raise exception 'Order not found'; end if; end if;
 if p_kind in ('return','exchange','replacement') then
 select * into i from order_items where id=p_item and order_id=p_order; if not found or o.status not in ('delivered','completed') or o.delivered_at is null then raise exception 'Item not eligible'; end if;
 days:=case p_kind when 'return' then i.return_days when 'exchange' then i.exchange_days else i.replacement_days end;
 if days<=0 or now()>o.delivered_at+make_interval(days=>days) then raise exception 'Policy window expired or unavailable'; end if;
 end if;
 if exists(select 1 from service_requests where user_id=auth.uid() and kind=p_kind and order_id is not distinct from p_order and item_id is not distinct from p_item and status in ('open','reviewing')) then raise exception 'An open request already exists'; end if;
 insert into service_requests(user_id,order_id,item_id,kind,reason) values(auth.uid(),p_order,p_item,p_kind,trim(p_reason)) returning id into rid; return rid;
end $$;
alter table order_items add column if not exists hsn_snapshot text;
-- Snapshot policy and channel price at billing time. Channel price is also enforced in place_order below.
create or replace function rp_snapshot_policy() returns trigger language plpgsql set search_path=public as $$ begin select p.return_days,p.exchange_days,p.replacement_days,p.hsn into new.return_days,new.exchange_days,new.replacement_days,new.hsn_snapshot from products p where p.id=new.product_id; return new; end $$;
drop trigger if exists rp_snapshot_policy on order_items; create trigger rp_snapshot_policy before insert on order_items for each row execute function rp_snapshot_policy();
-- Customer cancellation: before first assignment, even if packed. Paid online refunds require reconciliation.
create or replace function cancel_my_order(p_order uuid) returns void language plpgsql security definer set search_path=public as $$ declare o orders%rowtype; it order_items%rowtype; begin
 select * into o from orders where id=p_order and created_by=auth.uid() and source='online' for update;
 if not found or not exists(select 1 from profiles where id=auth.uid() and active) then raise exception 'Order not found'; end if;
 if o.status not in ('placed','packed') or o.assigned_to is not null or o.assigned_at is not null then raise exception 'Order has passed the cancellation window'; end if;
 for it in select * from order_items where order_id=p_order loop
 insert into stock(product_id,outlet_id,qty) values(it.product_id,o.outlet_id,it.qty) on conflict(product_id,outlet_id) do update set qty=stock.qty+excluded.qty;
 insert into stock_moves(product_id,outlet_id,change,reason,ref_id,by_user) values(it.product_id,o.outlet_id,it.qty,'cancel',p_order,auth.uid()); end loop;
 update orders set status='cancelled',cancel_reason='Cancelled by customer',cancelled_at=now(),refund_required=(payment_mode='razorpay' and paid) where id=p_order;
end $$;
-- Partial delivery retains the remaining stock reservation and original invoice. Cash is collected only at final delivery.
create or replace function record_partial_delivery(p_order uuid,p_items jsonb,p_note text) returns void language plpgsql security definer set search_path=public as $$ declare o orders%rowtype; it jsonb; n int; begin
 select * into o from orders where id=p_order for update;
 if not found or o.status<>'out_for_delivery' or not (is_admin() or (coalesce(o.assigned_to=auth.uid(),false) and exists(select 1 from profiles where id=auth.uid() and role='delivery' and active))) then raise exception 'Not allowed'; end if;
 if coalesce(trim(p_note),'')='' or jsonb_array_length(p_items)=0 then raise exception 'Provide quantities and note'; end if;
 for it in select * from jsonb_array_elements(p_items) loop
 n:=(it->>'qty')::int; if n<=0 then raise exception 'Quantity must be positive'; end if;
 update order_items set delivered_qty=delivered_qty+n where order_id=p_order and id=(it->>'id')::uuid and delivered_qty+n<=qty;
 if not found then raise exception 'Invalid delivered quantity'; end if; end loop;
 if not exists(select 1 from order_items where order_id=p_order and delivered_qty<qty) then raise exception 'Use final delivery for the last items'; end if;
 insert into delivery_events(order_id,actor,event,detail) values(p_order,auth.uid(),'partial_delivery',jsonb_build_object('items',p_items,'note',p_note));
end $$;
create or replace function rp_delivery_complete() returns trigger language plpgsql set search_path=public as $$ begin if new.status in ('delivered','completed') and old.status is distinct from new.status then update order_items set delivered_qty=qty where order_id=new.id; end if; return new; end $$;
drop trigger if exists rp_delivery_complete on orders; create trigger rp_delivery_complete after update of status on orders for each row execute function rp_delivery_complete();
-- Prevent accidental full stock reversal after any item was delivered.
create or replace function rp_cancel_guard() returns trigger language plpgsql set search_path=public as $$ begin if new.status='cancelled' and old.status<>'cancelled' then if old.status in ('delivered','completed') or exists(select 1 from order_items where order_id=old.id and delivered_qty>0) then raise exception 'Use a reconciled return/credit note for delivered items'; end if; new.refund_required:=new.payment_mode='razorpay' and new.paid; end if; if new.status='cancelled' and new.payment_mode='razorpay' and new.paid then new.refund_required:=true;end if; if old.assigned_at is not null and new.assigned_at is null then new.assigned_at:=old.assigned_at; end if; return new; end $$;
drop trigger if exists rp_cancel_guard on orders; create trigger rp_cancel_guard before update on orders for each row execute function rp_cancel_guard();
-- Admin or assigned courier can cancel a not-yet-delivered delivery (stock is restored atomically).
create or replace function cancel_delivery(p_order uuid,p_reason text) returns void language plpgsql security definer set search_path=public as $$ declare o orders%rowtype; it order_items%rowtype; begin
 select * into o from orders where id=p_order for update;
 if not found or o.status not in ('packed','out_for_delivery','failed') or o.fulfilment<>'delivery' or not (is_admin() or (coalesce(o.assigned_to=auth.uid(),false) and exists(select 1 from profiles where id=auth.uid() and role='delivery' and active))) then raise exception 'Not allowed'; end if;
 if coalesce(trim(p_reason),'')='' then raise exception 'Reason required'; end if;
 if exists(select 1 from order_items where order_id=p_order and delivered_qty>0) then raise exception 'Partial delivery must be reconciled by admin'; end if;
 for it in select * from order_items where order_id=p_order loop insert into stock(product_id,outlet_id,qty) values(it.product_id,o.outlet_id,it.qty) on conflict(product_id,outlet_id) do update set qty=stock.qty+excluded.qty; insert into stock_moves(product_id,outlet_id,change,reason,ref_id,by_user) values(it.product_id,o.outlet_id,it.qty,'cancel',p_order,auth.uid()); end loop;
 update orders set status='cancelled',cancel_reason=trim(p_reason),cancelled_at=now() where id=p_order;
end $$;
create or replace function point_in_polygon(p_lat double precision,p_lng double precision,p_polygon jsonb) returns boolean language plpgsql immutable set search_path=public as $$ declare n int:=jsonb_array_length(p_polygon); i int; j int; xi double precision; yi double precision; xj double precision; yj double precision; inside boolean:=false; begin
 if p_lat is null or p_lng is null or n<3 then return false; end if; j:=n-1;
 for i in 0..n-1 loop xi:=(p_polygon->i->>1)::double precision;yi:=(p_polygon->i->>0)::double precision;xj:=(p_polygon->j->>1)::double precision;yj:=(p_polygon->j->>0)::double precision;
 if (yi>p_lat)<>(yj>p_lat) then if p_lng < (xj-xi)*(p_lat-yi)/(yj-yi)+xi then inside:=not inside; end if; end if;j:=i;end loop;return inside;end $$;

-- Checkout wrapper: saved address map, invoice snapshots, no overwrite of customer identity for gifts.
create or replace function place_online_order_v2(p_items jsonb,p_name text,p_phone text,p_address text,p_pincode text,p_fulfilment text,p_payment text,p_note text,p_coupon text,p_address_id uuid default null,p_gst boolean default false) returns uuid language plpgsql security definer set search_path=public as $$ declare a customer_addresses%rowtype; c customer_preferences%rowtype; oid uuid; begin
 if coalesce(p_phone,'') !~ '^[0-9]{10}$' then raise exception 'Valid mobile required'; end if;
 if p_fulfilment='delivery' and coalesce(p_pincode,'') !~ '^[0-9]{6}$' then raise exception 'Valid pincode required'; end if;
 if p_address_id is not null then select * into a from customer_addresses where id=p_address_id and user_id=auth.uid(); if not found then raise exception 'Address not found'; end if; if p_fulfilment='delivery' and (a.address<>p_address or a.pincode<>p_pincode) then raise exception 'Choose saved address again'; end if; end if;
 if p_gst then select * into c from customer_preferences where user_id=auth.uid(); if c.gstin is null or coalesce(c.business_name,'')='' or coalesce(c.billing_state,'')='' then raise exception 'Complete GST details in account'; end if; end if;
 if p_fulfilment='delivery' and jsonb_array_length(coalesce((select value from settings where key='delivery_polygons'),'[]'::jsonb))>0 then if not exists(select 1 from jsonb_array_elements((select value from settings where key='delivery_polygons')) z where point_in_polygon(a.lat,a.lng,z)) then raise exception 'Address is outside our delivery zones';end if;end if;perform set_config('app.zone_verified','1',true);
 oid:=place_online_order(p_items,p_name,p_phone,p_address,p_pincode,p_fulfilment,p_payment,p_note,p_coupon);
 update orders set delivery_lat=case when p_fulfilment='delivery' then a.lat end, delivery_lng=case when p_fulfilment='delivery' then a.lng end, invoice_gstin=c.gstin,invoice_name=c.business_name,invoice_state=c.billing_state where id=oid;
 return oid;
end $$;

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
  if p_source is null or p_source not in ('online','pos','salesman') or (p_source='pos' and v_role<>'admin') or (p_source='salesman' and v_role<>'salesman') then raise exception 'Invalid sales channel'; end if;
  if v_role is null or v_role not in ('admin','salesman','customer') then raise exception 'Not signed in or role not allowed'; end if;
  if p_source in ('pos','salesman') and v_role not in ('admin','salesman') then
    raise exception 'Not allowed'; end if;
  if v_role = 'salesman' and v_user_outlet is not null and v_user_outlet <> p_outlet then
    raise exception 'Outlet not allowed'; end if;
  if v_role = 'customer' and p_source <> 'online' then raise exception 'Not allowed'; end if;
  -- Customers can only order through place_online_order() (which sets this flag), never by calling this directly.
  if p_source = 'online' and coalesce(current_setting('app.online_order', true), '') <> '1' then
    raise exception 'Not allowed'; end if;
  if v_role = 'admin' then v_disc := coalesce(p_discount,0); end if;  -- discounts: admin only
  if p_items is null or jsonb_array_length(p_items) = 0 then raise exception 'Empty order'; end if;

  insert into orders (id, bill_no, source, outlet_id, customer_id, created_by, subtotal, discount, total,
                      payment_mode, credit_days, paid)
  values (v_order, 'RP' || to_char(now(),'YY') || lpad(nextval('bill_seq')::text, 6, '0'),
          p_source, p_outlet, p_customer, auth.uid(), 0, 0, 0, p_payment, p_credit_days,
          p_payment in ('cash','upi','card'));

  for it in select * from jsonb_array_elements(p_items) loop
    v_qty := (it->>'qty')::int; if v_qty is null or v_qty<=0 then raise exception 'Invalid quantity'; end if;
    select * into pr from products where id = (it->>'product_id')::uuid and active;
    if not found or (p_source='online' and not pr.show_online) then raise exception 'Product not available'; end if;
    pr.price:=case p_source when 'pos' then coalesce(pr.pos_price,pr.price) when 'salesman' then coalesce(pr.salesman_price,pr.price) else pr.price end;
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

  if v_disc < 0 then raise exception 'Invalid discount'; end if;
  if v_disc > v_sub then v_disc := v_sub; end if;
  update orders set subtotal = v_sub, discount = v_disc, total = v_sub - v_disc where id = v_order;
  return v_order;
end $$;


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
  if not exists(select 1 from profiles where id=auth.uid() and active and role in ('customer','admin')) then raise exception 'Please sign in to place an order'; end if;
  if p_fulfilment='delivery' and jsonb_array_length(coalesce((select value from settings where key='delivery_polygons'),'[]'::jsonb))>0 and coalesce(current_setting('app.zone_verified',true),'')<>'1' then raise exception 'Choose a map-marked address';end if;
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
  if v_cust is not null and exists(select 1 from customers where id=v_cust and archived) then raise exception 'Customer account is archived';end if;
  if v_cust is null then
    insert into customers (name, phone, kind, state, address, user_id)
    values (trim(p_name), trim(p_phone), 'URD', v_state, nullif(trim(p_address), ''), auth.uid()) returning id into v_cust;
  else
    null; -- recipient belongs to order, not the customer master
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


create or replace function report_period(p_from date,p_to date, p_outlet uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if p_from>p_to then raise exception 'Invalid date range'; end if;
  if not is_admin() then raise exception 'Admin only'; end if;
  with o as (
    select * from orders
    where (created_at at time zone 'Asia/Kolkata')::date between p_from and p_to and (p_outlet is null or outlet_id = p_outlet)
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

-- Only allow physical deletion of customer masters that have no invoices. Archive others.
 drop policy if exists customers_admin_delete on customers; create policy customers_admin_delete on customers for delete to authenticated using(is_admin() and not exists(select 1 from orders where customer_id=customers.id));
revoke execute on function update_my_profile(text,text) from public,anon; grant execute on function update_my_profile(text,text) to authenticated;
revoke execute on function my_previous_products() from public,anon; grant execute on function my_previous_products() to authenticated;
revoke execute on function request_service(text,text,uuid,uuid) from public,anon; grant execute on function request_service(text,text,uuid,uuid) to authenticated;
revoke execute on function cancel_my_order(uuid) from public,anon; grant execute on function cancel_my_order(uuid) to authenticated;
revoke execute on function record_partial_delivery(uuid,jsonb,text) from public,anon; grant execute on function record_partial_delivery(uuid,jsonb,text) to authenticated;
revoke execute on function cancel_delivery(uuid,text) from public,anon; grant execute on function cancel_delivery(uuid,text) to authenticated;
revoke execute on function place_online_order_v2(jsonb,text,text,text,text,text,text,text,text,uuid,boolean) from public,anon; grant execute on function place_online_order_v2(jsonb,text,text,text,text,text,text,text,text,uuid,boolean) to authenticated;
revoke execute on function report_period(date,date,uuid) from public,anon; grant execute on function report_period(date,date,uuid) to authenticated;

-- Store settings and operations. Keep sensitive supplier cost in existing product_costs.
insert into settings(key,value) values ('delivery_polygons','[]'),('store_show_deals','true'),('store_show_categories','true'),('store_rail_limit','8'),('store_card_density','"comfortable"') on conflict(key) do nothing;
-- Customer order metadata may be corrected before dispatch. Financial edits must use invoice reversal/rebilling.
create or replace function admin_edit_delivery(p_order uuid,p_name text,p_phone text,p_address text,p_pin text,p_note text) returns void language plpgsql security definer set search_path=public as $$ declare o orders%rowtype;begin
 if not is_admin() then raise exception 'Admin only';end if;select * into o from orders where id=p_order for update;
 if not found or o.status not in ('placed','packed') or o.assigned_to is not null then raise exception 'Only unassigned open orders can be edited';end if;
 if p_phone !~ '^[0-9]{10}$' or (o.fulfilment='delivery' and p_pin !~ '^[0-9]{6}$') then raise exception 'Check mobile and pincode';end if;
 update orders set delivery_name=p_name,delivery_phone=p_phone,delivery_address=p_address,delivery_pincode=p_pin,note=p_note,delivery_lat=case when p_address=delivery_address and p_pin=delivery_pincode then delivery_lat end,delivery_lng=case when p_address=delivery_address and p_pin=delivery_pincode then delivery_lng end where id=p_order;
 insert into delivery_events(order_id,actor,event,detail) values(p_order,auth.uid(),'admin_edit',jsonb_build_object('old_name',o.delivery_name,'old_address',o.delivery_address,'old_phone',o.delivery_phone,'old_pincode',o.delivery_pincode));end $$;
-- Inventory snapshot includes zero balances and products without a stock row. Supplier filter means historical purchase association.
-- Explicit staff permissions: isolated read-only inventory and own customer support queue; no implied admin access.
alter table profiles drop constraint if exists profiles_role_check;
alter table profiles add constraint profiles_role_check check(role in ('admin','salesman','delivery','customer','staff'));
alter table profiles add column if not exists module_permissions text[] not null default '{}';
-- Staff support is scoped to service-request rows; administrators retain all privileges.
create or replace function has_module(p_module text) returns boolean language sql stable security definer set search_path=public as $$ select exists(select 1 from profiles where id=auth.uid() and active and (role='admin' or (role='staff' and p_module=any(module_permissions)))) $$;
drop policy if exists request_read on service_requests;create policy request_read on service_requests for select to authenticated using(user_id=auth.uid() or has_module('support'));
drop policy if exists request_admin on service_requests;create policy request_admin on service_requests for update to authenticated using(is_admin()) with check(is_admin());
create or replace function resolve_request(p_id uuid,p_status text) returns void language plpgsql security definer set search_path=public as $$ begin if not has_module('support') or p_status not in ('reviewing','resolved','rejected') then raise exception 'Not allowed';end if;update service_requests set status=p_status where id=p_id;if not found then raise exception 'Request not found';end if;end $$;
create or replace function inventory_register(p_outlet uuid,p_search text default '',p_brand text default '',p_category uuid default null,p_supplier uuid default null,p_offset int default 0) returns table(id uuid,name text,sku text,barcode text,brand text,category text,qty int,price numeric,pos_price numeric,salesman_price numeric,active boolean) language plpgsql stable security definer set search_path=public as $$ begin
 if not is_admin() and not exists(select 1 from profiles where id=auth.uid() and active and role='staff' and 'inventory'=any(module_permissions) and (outlet_id is null or outlet_id=p_outlet)) then raise exception 'Not allowed';end if;
 return query select p.id,p.name,p.sku,p.barcode,p.brand,c.name,coalesce(st.qty,0),p.price,coalesce(p.pos_price,p.price),coalesce(p.salesman_price,p.price),p.active from products p left join categories c on c.id=p.category_id left join stock st on st.product_id=p.id and st.outlet_id=p_outlet where (p_search='' or p.name ilike '%'||p_search||'%' or p.barcode ilike '%'||p_search||'%' or p.sku ilike '%'||p_search||'%') and (p_brand='' or p.brand ilike '%'||p_brand||'%') and (p_category is null or p.category_id=p_category) and (p_supplier is null or exists(select 1 from purchase_items pi join purchases pu on pu.id=pi.purchase_id where pi.product_id=p.id and pu.supplier_id=p_supplier and pu.status='received')) order by p.name,p.id limit 200 offset greatest(0,p_offset);end $$;
-- Existing delivered orders are historical; only quantities are backfilled, not invented return policies.
update order_items i set delivered_qty=i.qty from orders o where o.id=i.order_id and o.status in ('delivered','completed') and i.delivered_qty=0;

create or replace function start_audit_v2(p_outlet uuid, p_note text, p_category uuid default null,p_brand text default null,p_ids uuid[] default null) returns uuid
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
  where (p_category is null or p.category_id = p_category) and (p_brand is null or p.brand ilike p_brand) and (p_ids is null or p.id=any(p_ids));
  if not exists(select 1 from stock_audit_items where audit_id=v_id) then raise exception 'No matching products';end if;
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
    if v_cur <> it.system_qty then raise exception 'Stock changed since snapshot; restart the audit';end if;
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



revoke execute on function point_in_polygon(double precision,double precision,jsonb) from public,anon;grant execute on function point_in_polygon(double precision,double precision,jsonb) to authenticated;
revoke execute on function admin_edit_delivery(uuid,text,text,text,text,text) from public,anon;grant execute on function admin_edit_delivery(uuid,text,text,text,text,text) to authenticated;
revoke execute on function inventory_register(uuid,text,text,uuid,uuid,int) from public,anon;grant execute on function inventory_register(uuid,text,text,uuid,uuid,int) to authenticated;
revoke execute on function resolve_request(uuid,text) from public,anon;grant execute on function resolve_request(uuid,text) to authenticated;
revoke execute on function start_audit_v2(uuid,text,uuid,text,uuid[]) from public,anon;grant execute on function start_audit_v2(uuid,text,uuid,text,uuid[]) to authenticated;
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
    if (it->>'pos_price') is not null then update products set pos_price=(it->>'pos_price')::numeric where id=pr.id;end if;
    if (it->>'salesman_price') is not null then update products set salesman_price=(it->>'salesman_price')::numeric where id=pr.id;end if;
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


create or replace function set_delivery_status(p_order uuid, p_status text, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
declare o orders%rowtype; v_admin boolean := is_admin(); v_pay numeric(12,2);
begin
  select * into o from orders where id = p_order for update;
  if not found then raise exception 'Order not found'; end if;
  if o.fulfilment not in ('delivery','pickup') then raise exception 'Not a delivery or pickup order'; end if;
  if not v_admin and not (coalesce(o.assigned_to = auth.uid(),false)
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


revoke execute on function place_online_order(jsonb,text,text,text,text,text,text,text,text) from authenticated;
notify pgrst, 'reload schema';
commit;
