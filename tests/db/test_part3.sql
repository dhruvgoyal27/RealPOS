\set ON_ERROR_STOP on
\set A '00000000-0000-0000-0000-0000000000a1'
\set B '00000000-0000-0000-0000-0000000000b1'
\set C1 '00000000-0000-0000-0000-0000000000c1'
\set C2 '00000000-0000-0000-0000-0000000000c2'
\set CU '00000000-0000-0000-0000-0000000000d1'
\set P1 '00000000-0000-0000-0000-000000000001'

insert into auth.users (id,email,raw_user_meta_data) values (:'C2','deliv2@x.in','{"full_name":"Deliv2"}');
update profiles set role='delivery' where id=:'C2';
create temp table ids as select
  (select id from orders where fulfilment='delivery' limit 1) as del,
  (select id from orders where fulfilment='pickup' limit 1) as pick;
grant select on ids to authenticated;

set role authenticated; select set_config('request.jwt.claim.sub',:'A',false);
select t.fails($$select assign_delivery((select pick from ids),'00000000-0000-0000-0000-0000000000c1')$$,'Only delivery orders');
select t.fails($$select assign_delivery((select del from ids),'00000000-0000-0000-0000-0000000000d1')$$,'active delivery person');
select t.fails($$select set_delivery_status((select del from ids),'out_for_delivery')$$,'Cannot move');
select set_delivery_status((select del from ids),'packed');
select t.fails($$select set_delivery_status((select del from ids),'out_for_delivery')$$,'Assign a delivery person first');
select assign_delivery((select del from ids),:'C1');
select t.assert((select assigned_to from orders where id=(select del from ids))=:'C1'::uuid,'assigned');
reset role;

-- another delivery person sees nothing and can do nothing
set role authenticated; select set_config('request.jwt.claim.sub',:'C2',false);
select t.assert((select count(*) from orders)=0,'other delivery person sees no orders');
select t.fails($$select set_delivery_status((select del from ids),'out_for_delivery')$$,'Not allowed');
reset role;

-- assigned delivery person
set role authenticated; select set_config('request.jwt.claim.sub',:'C1',false);
select t.assert((select count(*) from orders)=1,'delivery person sees only assigned order');
select t.assert((select count(*) from order_items)>=1,'delivery person sees items of assigned order');
select t.assert((select count(*) from customers)=0,'delivery person cannot read customers table');
select t.assert((select count(*) from stock)=0,'delivery person cannot read stock');
select t.fails($$select set_delivery_status((select del from ids),'delivered')$$,'Cannot move');
select set_delivery_status((select del from ids),'out_for_delivery');
select t.fails($$select set_delivery_status((select del from ids),'failed','')$$,'Reason required');
select set_delivery_status((select del from ids),'delivered');
select t.assert((select cod_collected from orders where id=(select del from ids))=168,'COD collected = 118 + 50 delivery');
select t.assert((select paid from orders where id=(select del from ids)),'marked paid');
select t.fails($$select set_delivery_status((select del from ids),'packed')$$,'Cannot move');
select t.fails($$select settle_cod('00000000-0000-0000-0000-0000000000c1')$$,'Admin only');
select t.fails($$select cancel_order((select del from ids),'x')$$,'Admin only');
reset role;

set role authenticated; select set_config('request.jwt.claim.sub',:'A',false);
select t.assert((select settle_cod(:'C1'))=168,'settlement returns 168');
select t.assert((select settle_cod(:'C1'))=0,'second settlement returns 0');
select t.fails($$select set_delivery_status((select pick from ids),'completed')$$,'Cannot move');
select set_delivery_status((select pick from ids),'packed');
select set_delivery_status((select pick from ids),'completed');
select t.assert((select cod_collected from orders where id=(select pick from ids))=(select total from orders where id=(select pick from ids)),'pickup cash recorded');
reset role;
select t.assert((select cod_settled from orders where id=(select pick from ids)),'pickup cash settled immediately');

-- failed delivery -> reattempt -> cancel restores stock
set role authenticated; select set_config('request.jwt.claim.sub',:'CU',false);
create temp table f1 as select place_online_order('[{"product_id":"00000000-0000-0000-0000-000000000001","qty":1}]'::jsonb,'Ravi','9876543210','12 MG Road','411001','delivery','cod','') as id;
reset role;
grant select on f1 to authenticated;
create temp table q0 as select qty from stock where product_id=:'P1' and outlet_id=(select id from outlets where name='Main Outlet');
set role authenticated; select set_config('request.jwt.claim.sub',:'A',false);
select set_delivery_status((select id from f1),'packed'); select assign_delivery((select id from f1),:'C1');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub',:'C1',false);
select set_delivery_status((select id from f1),'out_for_delivery');
select set_delivery_status((select id from f1),'failed','Customer not available');
select t.fails($$select set_delivery_status((select id from f1),'out_for_delivery')$$,'Admin only');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub',:'A',false);
select set_delivery_status((select id from f1),'out_for_delivery');
select set_delivery_status((select id from f1),'failed','Customer refused');
select cancel_order((select id from f1),'Delivery failed');
reset role;
select t.assert((select qty from stock where product_id=:'P1' and outlet_id=(select id from outlets where name='Main Outlet'))=(select qty from q0)+1,'cancelling failed delivery restored stock');
\echo 'PART 3a OK (delivery)'

-- ================= REPORTS =================
create temp table today as select (now() at time zone 'Asia/Kolkata')::date as d;
grant select on today to authenticated;
select count(*) as live_orders, coalesce(sum(total),0) as live_total from orders where status<>'cancelled' \gset
select count(*) as cancelled_orders from orders where status='cancelled' \gset

set role authenticated; select set_config('request.jwt.claim.sub',:'A',false);
create temp table rep as select report_daily((select d from today)) as r;
create temp table rep2 as select report_averages((select d from today)) as r;
select t.assert((r->>'total')::numeric = :live_total, 'daily total equals sum of live orders') from rep;
select t.assert((r->>'orders')::int = :live_orders, 'daily order count') from rep;
select t.assert((r->>'cancelled_count')::int = :cancelled_orders, 'cancelled count') from rep;
select t.assert(abs((select sum((x->>'amount')::numeric) from rep, jsonb_array_elements(r->'by_source') x) - (r->>'total')::numeric) < 0.01, 'source split adds up to total') from rep;
select t.assert(abs((select sum((x->>'amount')::numeric) from rep, jsonb_array_elements(r->'by_payment') x) - (r->>'total')::numeric) < 0.01, 'payment split adds up to total') from rep;
select t.assert(abs((select sum((x->>'amount')::numeric) from rep, jsonb_array_elements(r->'by_category') x) - (r->>'total')::numeric) < 0.01, 'category split adds up to total') from rep;
select t.assert(jsonb_array_length(r->'by_category') = 2, 'two categories present') from rep;
select t.assert((select (x->>'k') from rep, jsonb_array_elements(r->'by_source') x where x->>'k'='online') = 'online', 'online source present') from rep;
select t.assert((r->>'profit') is not null, 'profit computed') from rep;
select t.assert((r2.r->>'month_total')::numeric = :live_total, 'month total equals live total (all test data is today)') from rep2 r2;
select t.assert((r2.r->>'fy_total')::numeric >= (r2.r->>'month_total')::numeric, 'fy total >= month total') from rep2 r2;
select t.assert((r2.r->>'month_avg_daily')::numeric > 0, 'month average per day computed') from rep2 r2;
select t.assert((r2.r->>'fy_avg_monthly')::numeric > 0, 'fy monthly average computed') from rep2 r2;
select t.assert((r2.r->'best_day'->>'amount')::numeric = :live_total, 'best day is today') from rep2 r2;
-- a past empty day returns zeros, not errors
select t.assert((report_daily(date '2020-01-01')->>'total')::numeric = 0, 'empty day returns zero');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub',:'B',false);
select t.fails($$select report_daily(current_date)$$,'Admin only');
select t.fails($$select report_averages(current_date)$$,'Admin only');
reset role;
\echo 'PART 3b OK (reports)'
