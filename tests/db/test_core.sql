\set ON_ERROR_STOP on
create schema if not exists t;
grant usage on schema t to authenticated, anon;
create or replace function t.assert(c boolean, msg text) returns void language plpgsql as $$
begin if not coalesce(c,false) then raise exception 'ASSERT FAILED: %', msg; end if; end $$;
create or replace function t.fails(q text, pat text) returns void language plpgsql as $$
begin
  begin execute q;
  exception when others then
    if sqlerrm ilike '%'||pat||'%' then return; end if;
    raise exception 'ASSERT FAILED: expected error like [%] but got [%] for: %', pat, sqlerrm, q;
  end;
  raise exception 'ASSERT FAILED: expected failure like [%] but it succeeded: %', pat, q;
end $$;
grant execute on all functions in schema t to authenticated, anon;

-- ---- fixtures (superuser) ----
truncate orders, order_items, stock_moves, stock, products, categories, customers, purchases, purchase_items, purchase_orders, po_items, suppliers, stock_audits, stock_audit_items, product_costs cascade;
delete from profiles; delete from auth.users;
insert into auth.users (id,email,raw_user_meta_data) values
 ('00000000-0000-0000-0000-0000000000a1','admin@x.in','{"full_name":"Admin"}'),
 ('00000000-0000-0000-0000-0000000000b1','sales@x.in','{"full_name":"Sales"}'),
 ('00000000-0000-0000-0000-0000000000c1','deliv@x.in','{"full_name":"Deliv"}'),
 ('00000000-0000-0000-0000-0000000000d1','cust@x.in','{"full_name":"Cust"}'),
 ('00000000-0000-0000-0000-0000000000d2','cust2@x.in','{"full_name":"Cust2"}');
select t.assert((select count(*) from profiles)=5 and (select role from profiles where id='00000000-0000-0000-0000-0000000000d1')='customer','signup trigger makes customer profiles');
insert into outlets (name) values ('Branch B');
update profiles set role='admin' where id='00000000-0000-0000-0000-0000000000a1';
update profiles set role='salesman', outlet_id=(select id from outlets where name='Main Outlet') where id='00000000-0000-0000-0000-0000000000b1';
update profiles set role='delivery' where id='00000000-0000-0000-0000-0000000000c1';

-- ================= ADMIN: catalogue + stock =================
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false);
insert into categories (id,name) values ('00000000-0000-0000-0000-00000000ca01','Phones'),('00000000-0000-0000-0000-00000000ca02','Cables');
insert into products (id,name,category_id,price,gst_rate,sku) values
 ('00000000-0000-0000-0000-000000000001','Phone X','00000000-0000-0000-0000-00000000ca01',118,18,'PX'),
 ('00000000-0000-0000-0000-000000000002','Cable Y','00000000-0000-0000-0000-00000000ca02',50,5,'CY');
insert into product_costs (product_id,cost) values ('00000000-0000-0000-0000-000000000001',80),('00000000-0000-0000-0000-000000000002',20);
select set_stock('00000000-0000-0000-0000-000000000001',(select id from outlets where name='Main Outlet'),10,'opening stock');
select set_stock('00000000-0000-0000-0000-000000000002',(select id from outlets where name='Main Outlet'),5,'opening stock');
select t.fails($$select set_stock('00000000-0000-0000-0000-000000000001',(select id from outlets limit 1),-1,'x')$$,'negative');
reset role;
select t.assert((select qty from stock where product_id='00000000-0000-0000-0000-000000000001' and outlet_id=(select id from outlets where name='Main Outlet'))=10,'stock set');
select t.assert((select count(*) from stock_moves where reason like 'adjust:%')=2,'adjustments logged');

-- ================= SALESMAN =================
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false);
select t.fails($$select set_stock('00000000-0000-0000-0000-000000000001',(select id from outlets limit 1),99,'x')$$,'Admin only');
select t.fails($$insert into products (name,price) values ('hack',1)$$,'row-level security');
-- discount must be ignored for salesman
create temp table s1 as select place_order((select id from outlets where name='Main Outlet'),null,'salesman','cash',null,50,
  '[{"product_id":"00000000-0000-0000-0000-000000000001","qty":2}]'::jsonb) as id;
select t.assert((select discount from orders where id=(select id from s1))=0 and (select total from orders where id=(select id from s1))=236,'salesman discount ignored, total 236');
select t.assert((select source from orders where id=(select id from s1))='salesman','source tagged salesman');
select t.fails($$select place_order((select id from outlets where name='Branch B'),null,'salesman','cash',null,0,'[{"product_id":"00000000-0000-0000-0000-000000000001","qty":1}]'::jsonb)$$,'Outlet not allowed');
select t.fails($$select place_order((select id from outlets where name='Main Outlet'),null,'salesman','cash',null,0,'[{"product_id":"00000000-0000-0000-0000-000000000001","qty":99}]'::jsonb)$$,'Insufficient stock');
select t.fails($$select place_order((select id from outlets where name='Main Outlet'),null,'salesman','cash',null,0,'[]'::jsonb)$$,'Empty order');
select t.fails($$select cancel_order((select id from s1),'nope')$$,'Admin only');
select t.assert((select count(*) from orders)=1,'salesman sees own order only (1)');
select t.assert((select count(*) from product_costs)=0,'salesman cannot read cost prices');
reset role;
select t.assert((select qty from stock where product_id='00000000-0000-0000-0000-000000000001' and outlet_id=(select id from outlets where name='Main Outlet'))=8,'stock reduced to 8 after sale; failed orders rolled back');
select t.assert((select count(*) from orders)=1,'no orphan orders from failed attempts');

-- ================= ADMIN: POS sale with discount, cancel =================
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false);
create temp table a1 as select place_order((select id from outlets where name='Main Outlet'),null,'pos','upi',null,18,
  '[{"product_id":"00000000-0000-0000-0000-000000000001","qty":1}]'::jsonb) as id;
select t.assert((select total from orders where id=(select id from a1))=100,'admin discount applied: 118-18=100');
select t.fails($$select cancel_order((select id from a1),'')$$,'Reason required');
select cancel_order((select id from a1),'Wrong entry');
select t.assert((select status from orders where id=(select id from a1))='cancelled','order cancelled');
select t.fails($$select cancel_order((select id from a1),'again')$$,'Already cancelled');
reset role;
select t.assert((select qty from stock where product_id='00000000-0000-0000-0000-000000000001' and outlet_id=(select id from outlets where name='Main Outlet'))=8,'cancel restored stock back to 8');

-- credit sale needs nothing special at DB level; payment mode accepted
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000a1',false);
select place_order((select id from outlets where name='Main Outlet'),null,'pos','credit',15,0,'[{"product_id":"00000000-0000-0000-0000-000000000002","qty":1}]'::jsonb);
select t.assert((select paid from orders where payment_mode='credit')=false,'credit sale is unpaid');
reset role;
\echo 'CORE PART 1 OK'
