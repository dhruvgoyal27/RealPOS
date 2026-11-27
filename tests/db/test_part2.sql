\set ON_ERROR_STOP on
\set A '00000000-0000-0000-0000-0000000000a1'
\set P1 '00000000-0000-0000-0000-000000000001'
\set P2 '00000000-0000-0000-0000-000000000002'

-- ================= PURCHASES / PO (admin) =================
set role authenticated; select set_config('request.jwt.claim.sub',:'A',false);
insert into suppliers (id,name,gstin) values ('00000000-0000-0000-0000-0000000005a1','Acme Supplies','27ABCDE1234F1Z5');
select t.fails($$select create_purchase('00000000-0000-0000-0000-0000000005a1',(select id from outlets where name='Main Outlet'),'I0',current_date,0,null,'[]'::jsonb)$$,'at least one item');
create temp table pu1 as select create_purchase('00000000-0000-0000-0000-0000000005a1',(select id from outlets where name='Main Outlet'),'INV-1',current_date,100,null,
  '[{"product_id":"00000000-0000-0000-0000-000000000001","qty":5,"cost":85}]'::jsonb) as id;
select t.assert((select total from purchases where id=(select id from pu1))=425,'purchase total 5x85');
select t.assert((select paid_amount from purchases where id=(select id from pu1))=100,'paid recorded');
select t.assert((select cost from product_costs where product_id='00000000-0000-0000-0000-000000000001')=85,'latest cost updated');
select t.fails($$select create_purchase('00000000-0000-0000-0000-0000000005a1',(select id from outlets where name='Main Outlet'),'inv-1',current_date,0,null,'[{"product_id":"00000000-0000-0000-0000-000000000001","qty":1,"cost":1}]'::jsonb)$$,'purchases_inv_uq');
select record_purchase_payment((select id from pu1),50);
select t.assert((select paid_amount from purchases where id=(select id from pu1))=150,'payment added');
select record_purchase_payment((select id from pu1),99999);
select t.assert((select paid_amount from purchases where id=(select id from pu1))=425,'payment capped at total');
select t.fails($$select record_purchase_payment((select id from pu1),0)$$,'above zero');
reset role;
select t.assert((select qty from stock where product_id=:'P1' and outlet_id=(select id from outlets where name='Main Outlet'))=13,'purchase added 5 stock (8+5)');

set role authenticated; select set_config('request.jwt.claim.sub',:'A',false);
select cancel_purchase((select id from pu1),'Wrong bill');
select t.fails($$select cancel_purchase((select id from pu1),'again')$$,'Already cancelled');
reset role;
select t.assert((select qty from stock where product_id=:'P1' and outlet_id=(select id from outlets where name='Main Outlet'))=8,'purchase cancel reversed stock');
-- same invoice can be re-entered after cancelling
set role authenticated; select set_config('request.jwt.claim.sub',:'A',false);
select create_purchase('00000000-0000-0000-0000-0000000005a1',(select id from outlets where name='Main Outlet'),'INV-1',current_date,0,null,'[{"product_id":"00000000-0000-0000-0000-000000000001","qty":2,"cost":85}]'::jsonb);
-- cannot cancel a purchase whose stock was already sold
create temp table pu2 as select create_purchase('00000000-0000-0000-0000-0000000005a1',(select id from outlets where name='Main Outlet'),'INV-2',current_date,0,null,'[{"product_id":"00000000-0000-0000-0000-000000000002","qty":3,"cost":20}]'::jsonb) as id;
select place_order((select id from outlets where name='Main Outlet'),null,'pos','cash',null,0,'[{"product_id":"00000000-0000-0000-0000-000000000002","qty":6}]'::jsonb);
select t.fails($$select cancel_purchase((select id from pu2),'oops')$$,'already been sold');
-- purchase order flow
create temp table po1 as select create_po('00000000-0000-0000-0000-0000000005a1',(select id from outlets where name='Main Outlet'),current_date+3,'urgent',
  '[{"product_id":"00000000-0000-0000-0000-000000000001","qty":10,"cost":85},{"product_id":"00000000-0000-0000-0000-000000000002","qty":4,"cost":20}]'::jsonb) as id;
select t.assert((select po_no from purchase_orders where id=(select id from po1)) like 'PO%','PO number generated');
select create_purchase('00000000-0000-0000-0000-0000000005a1',(select id from outlets where name='Main Outlet'),'INV-3',current_date,0,(select id from po1),'[{"product_id":"00000000-0000-0000-0000-000000000001","qty":10,"cost":85}]'::jsonb);
select t.assert((select status from purchase_orders where id=(select id from po1))='partial','PO partial after receiving 1 of 2 lines');
create temp table pu4 as select create_purchase('00000000-0000-0000-0000-0000000005a1',(select id from outlets where name='Main Outlet'),'INV-4',current_date,0,(select id from po1),'[{"product_id":"00000000-0000-0000-0000-000000000002","qty":4,"cost":20}]'::jsonb) as id;
select t.assert((select status from purchase_orders where id=(select id from po1))='received','PO received when all lines done');
select cancel_purchase((select id from pu4),'returned');
select t.assert((select status from purchase_orders where id=(select id from po1))='partial','PO goes back to partial after cancelling receipt');
reset role;

-- ================= STOCK AUDIT =================
set role authenticated; select set_config('request.jwt.claim.sub',:'A',false);
create temp table au as select start_audit((select id from outlets where name='Main Outlet'),'test count') as id;
select t.fails($$select start_audit((select id from outlets where name='Main Outlet'),'dup')$$,'already open');
select t.assert((select count(*) from stock_audit_items where audit_id=(select id from au))=2,'audit snapshot has both products');
update stock_audit_items set counted_qty = system_qty - 2 where audit_id=(select id from au) and product_id=:'P1';
update stock_audit_items set counted_qty = system_qty where audit_id=(select id from au) and product_id=:'P2';
select t.fails($$select apply_audit((select id from au))$$,'reason for every mismatch');
update stock_audit_items set reason='Damage' where audit_id=(select id from au) and product_id=:'P1';
create temp table before_qty as select qty from stock where product_id=:'P1' and outlet_id=(select id from outlets where name='Main Outlet');
select t.assert((select apply_audit((select id from au)))=1,'apply changed 1 item');
select t.assert((select qty from stock where product_id=:'P1' and outlet_id=(select id from outlets where name='Main Outlet'))=(select qty from before_qty)-2,'audit corrected stock by -2');
select t.fails($$select apply_audit((select id from au))$$,'already applied');
reset role;
select t.assert((select count(*) from stock_moves where reason='audit: Damage')=1,'audit move logged with reason');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000b1',false);
select t.fails($$select start_audit((select id from outlets limit 1),'x')$$,'Admin only');
reset role;
\echo 'PART 2a OK (purchases, PO, audit)'

-- ================= CUSTOMER / ONLINE / SECURITY =================
create temp table beforeq as select qty from stock where product_id=:'P1' and outlet_id=(select id from outlets where name='Main Outlet');
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d1',false);
select t.fails($$select place_order((select id from outlets limit 1),null,'online','cod',null,0,'[{"product_id":"00000000-0000-0000-0000-000000000001","qty":1}]'::jsonb)$$,'Not allowed');
select t.fails($$select place_online_order('[{"product_id":"00000000-0000-0000-0000-000000000001","qty":1}]'::jsonb,'Ravi','9876543210','','411001','delivery','cod','')$$,'address is required');
select t.fails($$select place_online_order('[{"product_id":"00000000-0000-0000-0000-000000000001","qty":1}]'::jsonb,'','','x','411001','delivery','cod','')$$,'Name and phone');
select t.fails($$select place_online_order('[{"product_id":"00000000-0000-0000-0000-000000000001","qty":1}]'::jsonb,'Ravi','9876543210','x','411001','delivery','upi','')$$,'Choose a payment method');
create temp table o1 as select place_online_order('[{"product_id":"00000000-0000-0000-0000-000000000001","qty":1}]'::jsonb,'Ravi','9876543210','12 MG Road','411001','delivery','cod','ring bell') as id;
select t.assert((select source from orders where id=(select id from o1))='online','source online');
select t.assert((select total from orders where id=(select id from o1))=118,'price from DB (118)');
select t.assert((select delivery_charge from orders where id=(select id from o1))=50,'delivery charge 50 under free limit');
select t.assert((select delivery_name from orders where id=(select id from o1))='Ravi','delivery name stored');
select t.assert((select count(*) from orders)=1,'customer sees only own order');
select t.assert((select count(*) from stock)=0,'customer cannot read stock');
select t.assert((select count(*) from product_costs)=0,'customer cannot read cost');
select t.assert((select count(*) from products)=2,'customer can read catalogue');
select t.assert((select count(*) from customers)=1,'customer sees only own record');
update orders set total=1 where id=(select id from o1);
select t.assert((select count(*) from stock_moves)=0,'customer cannot read stock moves');
-- free delivery above limit: need > 1000 value; use pickup (no charge)
create temp table o2 as select place_online_order('[{"product_id":"00000000-0000-0000-0000-000000000002","qty":1}]'::jsonb,'Ravi','9876543210','','','pickup','cod','') as id;
select t.assert((select delivery_charge from orders where id=(select id from o2))=0,'pickup has no delivery charge');
reset role;
select t.assert((select total from orders where id=(select id from o1))=118,'customer UPDATE on orders changed nothing (RLS)');
select t.assert((select qty from stock where product_id=:'P1' and outlet_id=(select id from outlets where name='Main Outlet'))=(select qty from beforeq)-1,'online order deducted stock');
select t.assert((select count(*) from customers where user_id='00000000-0000-0000-0000-0000000000d1')=1,'one customer record reused, not duplicated');

set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d2',false);
select t.assert((select count(*) from orders)=0,'other customer sees no orders');
reset role;

-- anonymous visitor (no JWT subject)
select set_config('request.jwt.claim.sub','',false);
set role anon;
select t.assert((select count(*) from products)=2,'anon can browse products');
select t.assert((select count(*) from product_costs)=0,'anon cannot read costs');
select t.assert((select count(*) from orders)=0,'anon cannot read orders');
select t.assert((select count(*) from stock)=0,'anon cannot read stock');
select t.assert((select max(qty) from store_stock(array[:'P1'::uuid]))<=20,'public stock is capped at 20');
select t.fails($$select place_online_order('[{"product_id":"00000000-0000-0000-0000-000000000001","qty":1}]'::jsonb,'A','1','x','1','delivery','cod','')$$,'permission denied');
select t.fails($$select cancel_order(gen_random_uuid(),'x')$$,'permission denied');
select t.fails($$select report_daily(current_date)$$,'permission denied');
select t.fails($$select set_stock(gen_random_uuid(),gen_random_uuid(),1,'x')$$,'permission denied');
reset role;

-- settings: pincode restriction + minimum order (admin edits via settings table)
set role authenticated; select set_config('request.jwt.claim.sub',:'A',false);
update settings set value='["411001"]'::jsonb where key='delivery_pincodes';
update settings set value='500'::jsonb where key='min_order';
reset role;
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000d1',false);
select t.fails($$select place_online_order('[{"product_id":"00000000-0000-0000-0000-000000000001","qty":1}]'::jsonb,'R','9','addr','999999','delivery','cod','')$$,'do not deliver');
select t.fails($$select place_online_order('[{"product_id":"00000000-0000-0000-0000-000000000001","qty":1}]'::jsonb,'R','9','addr','411001','delivery','cod','')$$,'Minimum order');
update settings set value='0'::jsonb where key='min_order';
reset role;
select t.assert((select value from settings where key='min_order')='500'::jsonb,'customer cannot change settings (RLS)');
update settings set value='[]'::jsonb where key='delivery_pincodes'; update settings set value='0'::jsonb where key='min_order';
select t.assert((select count(*) from orders where payment_mode='cod' and source='online')=2,'failed online orders left nothing behind');
\echo 'PART 2b OK (customer, anon, settings)'
