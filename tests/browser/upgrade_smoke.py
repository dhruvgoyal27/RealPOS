from pathlib import Path
from playwright.sync_api import sync_playwright
from http.server import ThreadingHTTPServer,SimpleHTTPRequestHandler
import threading,os
ROOT=Path(__file__).resolve().parents[2];os.chdir(ROOT)
class Quiet(SimpleHTTPRequestHandler):
 def log_message(self,*a):pass
server=ThreadingHTTPServer(('127.0.0.1',0),Quiet);threading.Thread(target=server.serve_forever,daemon=True).start();base=f'http://127.0.0.1:{server.server_port}/'
fake=(ROOT/'tests/browser/fake_supabase.js').read_text()+'''\nwindow.__rpc.report_period=window.__rpc.report_daily;window.__rpc.my_previous_products=()=>[{product_id:'p1'}];window.__rpc.place_online_order_v2=window.__rpc.place_online_order;window.__rpc.inventory_register=()=>[{id:'p1',name:'Phone X',qty:10,price:11800,pos_price:11000,salesman_price:11200,active:true}];window.__rpc.report_gst=()=>({sales_taxable:100,sales_gst:18,purchase_taxable:50,purchase_gst:9,net_payable:9});window.__data.products[0].image_urls=[];window.__data.products[0].recommended_ids=['p2'];window.__data.products[0].delivery_minutes=30;window.__data.products[0].return_days=7;window.__data.customers[0].archived=false;'''
config=(ROOT/'tests/browser/fake_config.js').read_text();results=[]
with sync_playwright() as pw:
 browser=pw.chromium.launch(executable_path=os.environ.get('CHROMIUM_PATH') or None,args=['--no-sandbox'])
 def page(role,path,selector,action=None,width=1360):
  ctx=browser.new_context(viewport={'width':width,'height':900},service_workers='block');pg=ctx.new_page();errors=[];pg.on('pageerror',lambda e:errors.append(str(e)))
  def route(r):
   u=r.request.url
   if u.endswith('/js/config.js'):return r.fulfill(body=config,content_type='application/javascript')
   if 'cdn.jsdelivr.net' in u:return r.fulfill(body=fake,content_type='application/javascript')
   if u.startswith(base):return r.continue_()
   return r.abort()
  pg.route('**/*',route)
  if role:pg.add_init_script(f"window.__role='{role}';window.__uid='u-{'cust' if role=='customer' else 'del' if role=='delivery' else role}';")
  try:
   pg.goto(base+path);pg.wait_for_selector(selector,timeout=3500)
   if action:action(pg)
   pg.wait_for_timeout(200);assert not errors,errors
   results.append((path,'PASS'))
  except Exception as e:results.append((path,'FAIL '+str(e).split('\n')[0]))
  ctx.close()
 def product(pg):
  pg.locator('[data-open="p1"]').first.click(timeout=2000);pg.wait_for_selector('#checkPin');pg.fill('#checkPin','400001');pg.click('#checkEta');assert '30 minutes' in pg.inner_text('#pinResult');pg.locator('#dlgP [data-wish]').click();assert '♥' in pg.locator('#dlgP [data-wish]').inner_text();pg.click('#pClose');pg.locator('[data-add="p1"]').first.click();pg.click('#cartBtn');pg.wait_for_selector('#recommendations .pc',timeout=2500);pg.click('#toCheckout');pg.wait_for_selector('#savedAddress')
 page('customer','index.html','.pc',product,390)
 page('customer','index.html#again','.pc')
 page('customer','account.html','#addressList')
 page('customer','my-orders.html','#list .oc')
 page('admin','admin/index.html','#rep .kpi')
 page('admin','admin/products.html','#btnAdd',lambda pg:(pg.click('#btnAdd'),pg.wait_for_selector('#f_images')))
 page('admin','admin/inventory.html','#inventoryRows tr')
 page('admin','admin/support.html','#supportRows tr')
 page('admin','admin/layout.html','#layoutForm')
 page('admin','admin/gst.html','#gstSummary .card')
 page('admin','pos.html','#plist .pitem')
 page('salesman','salesman.html','#plist .pitem')
 page('delivery','delivery.html','#list .dc')
 browser.close()
for x in results:print(*x)
server.shutdown()
if any('FAIL' in x[1] for x in results):raise SystemExit(1)
