\set ON_ERROR_STOP on
\set A '00000000-0000-0000-0000-0000000000a1'
\set CU '00000000-0000-0000-0000-0000000000d1'
\set CU2 '00000000-0000-0000-0000-0000000000d2'
\set C1 '00000000-0000-0000-0000-0000000000c1'
\set P1 '00000000-0000-0000-0000-000000000001'

-- ===== banners & pages =====
select t.assert((select count(*) from pages)=4,'4 default policy pages seeded');
set role authenticated; select set_config('request.jwt.claim.sub',:'A',false);
insert into banners (id,image_url,title,sort,active) values ('00000000-0000-0000-0000-00000000ba01','https://x/img.webp','Sale',1,true),('00000000-0000-0000-0000-00000000ba02','https://x/hidden.webp','Draft',2,false);
insert into pages (slug,title,body) values ('about','About us','Hello');
select t.fails($$insert into pages (slug,title) values ('Bad Slug','x')$$,'check');
reset role;
select set_config('request.jwt.claim.sub','',false);
set role anon;
select t.assert((select count(*) from banners)=1,'anon sees only active banners');
select t.assert((select count(*) from pages)=5,'anon sees all active pages');
select t.fails($$insert into banners (image_url) values ('x')$$,'row-level security');
reset role;
set role authenticated; select set_config('request.jwt.claim.sub',:'CU',false);
select t.fails($$insert into pages (slug,title) values ('hack','x')$$,'row-level security');
delete from banners; update pages set body='defaced';
reset role;
select t.assert((select count(*) from banners)=2 and (select count(*) from pages where body='defaced')=0,'customer cannot edit/delete banners or pages');

-- ===== online payment (Razorpay) at DB level =====
set role authenticated; select set_config('request.jwt.claim.sub',:'CU',false);
select t.fails($$select place_online_order('[{"product_id":"00000000-0000-0000-0000-000000000001","qty":1}]'::jsonb,'R','9876543210','addr','411001','delivery','razorpay','')$$,'not available');
reset role;
update settings set value='true'::jsonb where key='razorpay_enabled';
update settings set value='false'::jsonb where key='cod_enabled';
create temp table qb as select qty from stock where product_id=:'P1' and outlet_id=(select id from outlets where name='Main Outlet');
set role authenticated; select set_config('request.jwt.claim.sub',:'CU',false);
select t.fails($$select place_online_order('[{"product_id":"00000000-0000-0000-0000-000000000001","qty":1}]'::jsonb,'R','9876543210','addr','411001','delivery','cod','')$$,'Cash on delivery is not available');
create temp table r1 as select place_online_order('[{"product_id":"00000000-0000-0000-0000-000000000001","qty":1}]'::jsonb,'R','9876543210','addr','411001','delivery','razorpay','') as id;
select t.assert((select paid from orders where id=(select id from r1))=false and (select payment_mode from orders where id=(select id from r1))='razorpay','razorpay order starts unpaid');
reset role;
select t.assert((select qty from stock where product_id=:'P1' and outlet_id=(select id from outlets where name='Main Outlet'))=(select qty from qb)-1,'stock held while awaiting payment');
-- cannot pack/ship until paid
set role authenticated; select set_config('request.jwt.claim.sub',:'A',false);
select t.fails($$select set_delivery_status((select id from r1),'packed')$$,'payment has not been received');
reset role;
-- payment confirmed by the webhook / verify function (service role = superuser here)
update orders set paid=true, razorpay_payment_id='pay_TEST1' where id=(select id from r1);
set role authenticated; select set_config('request.jwt.claim.sub',:'A',false);
select set_delivery_status((select id from r1),'packed');
reset role;
-- a second order that is never paid: released after 45 minutes, stock returned
create temp table qc as select qty from stock where product_id=:'P1' and outlet_id=(select id from outlets where name='Main Outlet');
set role authenticated; select set_config('request.jwt.claim.sub',:'CU2',false);
create temp table r2 as select place_online_order('[{"product_id":"00000000-0000-0000-0000-000000000001","qty":2}]'::jsonb,'S','9876500000','addr2','411001','delivery','razorpay','') as id;
reset role;
grant select on r2 to authenticated;
select t.assert((select qty from stock where product_id=:'P1' and outlet_id=(select id from outlets where name='Main Outlet'))=(select qty from qc)-2,'stock held for unpaid order');
update orders set created_at = now() - interval '44 minutes' where id=(select id from r2);
set role authenticated; select set_config('request.jwt.claim.sub',:'A',false);
select t.assert(release_unpaid()=0,'not released before 45 minutes');
reset role;
update orders set created_at = now() - interval '46 minutes' where id=(select id from r2);
set role authenticated; select set_config('request.jwt.claim.sub',:'A',false);
select t.assert(release_unpaid()=1,'released after 45 minutes');
reset role;
select t.assert((select status from orders where id=(select id from r2))='cancelled','unpaid order auto-cancelled');
select t.assert((select qty from stock where product_id=:'P1' and outlet_id=(select id from outlets where name='Main Outlet'))=(select qty from qc),'stock returned');
select t.assert((select status from orders where id=(select id from r1))='packed','paid order untouched by release');
-- late payment on an already-cancelled order is still recorded as paid (admin sees a refund is due)
update orders set paid=true, razorpay_payment_id='pay_LATE' where id=(select id from r2);
select t.assert((select count(*) from orders where status='cancelled' and paid and payment_mode='razorpay')=1,'cancelled-but-paid order is detectable for refund');
update settings set value='true'::jsonb where key='cod_enabled';
update settings set value='false'::jsonb where key='razorpay_enabled';

-- ===== re-running the whole schema keeps data and policies =====
\echo 'PART 4 OK (banners, pages, online payment)'
