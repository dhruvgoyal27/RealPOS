"""DOM smoke checks with a fake backend. No external network or real database writes."""
from pathlib import Path
from bs4 import BeautifulSoup
from playwright.sync_api import sync_playwright
import os,json
ROOT=Path(__file__).resolve().parents[2]
fake=(ROOT/'tests/browser/fake_supabase.js').read_text()+'''
window.__rpc.report_period=window.__rpc.report_daily;window.__rpc.my_previous_products=()=>[{product_id:'p1'}];window.__rpc.place_online_order_v3=window.__rpc.place_online_order;window.__rpc.inventory_register=()=>[{id:'p1',name:'Phone X',qty:10,price:11800,pos_price:11000,salesman_price:11200,active:true}];window.__rpc.operations_overview=()=>({daily:[{day:'2026-12-01',amount:1200,orders:2}],pending_delivery:3,unpaid_online:1,refund_review:0,open_support:2,zero_stock:1,low_stock:1,stock_alerts:[{name:'Phone X',outlet:'Main',qty:1,threshold:2}]});window.__rpc.report_gst=()=>({sales_taxable:100,sales_gst:18,purchase_taxable:50,purchase_gst:9,net_payable:9});window.__data.products[0].image_urls=[];window.__data.products[0].recommended_ids=['p2'];window.__data.products[0].delivery_minutes=30;window.__data.products[0].return_days=7;window.__data.customers[0].archived=false;window.__data.products[0].featured=true;
'''
config=(ROOT/'tests/browser/fake_config.js').read_text()
results=[]
def html(path,role):
 p=ROOT/path;soup=BeautifulSoup(p.read_text(),'html.parser')
 for link in soup.find_all('link'):
  href=link.get('href','');target=p.parent/href
  if href.endswith('.css') and target.is_file():
   st=soup.new_tag('style');st.string=target.read_text();link.replace_with(st)
  else:link.decompose()
 for sc in soup.find_all('script',src=True):
  src=sc['src'];del sc['src'];target=p.parent/src
  sc.string=fake if 'supabase-js' in src else config if src.endswith('config.js') else target.read_text() if target.is_file() else ''
 pre=soup.new_tag('script');pre.string='''const backing=new Map();Object.defineProperty(window,'localStorage',{value:{getItem:k=>backing.get(k)||null,setItem:(k,v)=>backing.set(k,String(v)),removeItem:k=>backing.delete(k)}});if(!crypto.randomUUID)crypto.randomUUID=()=>"fe8520c1-3ac7-481e-81dd-11aa2211bcde";'''+f'window.__role={json.dumps(role)};window.__uid="u-{"cust" if role=="customer" else "del" if role=="delivery" else role}";';soup.head.insert(0,pre)
 return str(soup)
with sync_playwright() as pw:
 browser=pw.chromium.launch(executable_path=os.environ.get('CHROMIUM_PATH','/usr/bin/chromium'),args=['--no-sandbox'])
 def run(path,role,selector,action=None,width=1360):
  ctx=browser.new_context(viewport={'width':width,'height':900},service_workers='block');pg=ctx.new_page();errors=[];pg.on('pageerror',lambda e:errors.append(str(e)));pg.route('**/*',lambda r:r.abort())
  try:
   pg.set_content(html(path,role),wait_until='domcontentloaded');pg.wait_for_selector(selector,timeout=4000)
   if action:action(pg)
   pg.wait_for_timeout(100);assert not errors,errors
   results.append((path,role,'PASS'))
  except Exception as e:results.append((path,role,'FAIL '+str(e).split('\n')[0]+' '+str(errors)))
  ctx.close()
 def studio(pg):
  pg.click('#newRail');pg.fill('#rTitle','Daily essentials');pg.select_option('#rType','featured');pg.click('#saveRails');assert pg.evaluate("__calls.some(c=>c[0]==='settings'&&c[1]==='upsert'&&c[2].includes('home_custom_rails'))")
  pg.locator('#sequence [data-move][data-dir="1"]').first.click();pg.click('#saveLook');assert pg.evaluate("__calls.some(c=>c[0]==='settings'&&c[2].includes('home_section_order'))")
 def shop(pg):
  pg.locator('[data-open="p1"]').first.click();pg.wait_for_selector('#checkPin');pg.fill('#checkPin','400001');pg.click('#checkEta');assert '30 minutes' in pg.inner_text('#pinResult');pg.click('#pClose');pg.locator('[data-add="p1"]').first.click();pg.click('#cartBtn');pg.click('#toCheckout');pg.wait_for_selector('#coGo');pg.fill('#co_name','Demo customer');pg.fill('#co_phone','9876543210');pg.select_option('#savedAddress','');pg.fill('#co_addr','Test address');pg.fill('#co_pin','411001');pg.click('#coGo');pg.wait_for_selector('#dlgOk[open]');assert pg.evaluate("__calls.some(c=>c[1]==='place_online_order_v3'&&c[2].includes('p_key'))")
 run('index.html','customer','.pc',shop,390)
 run('account.html','customer','#addressList')
 run('my-orders.html','customer','#list .oc')
 run('admin/index.html','admin','#rep .kpi',lambda pg:pg.wait_for_selector('#ops .ops-grid'))
 run('admin/merchandising.html','admin','#sequence',studio)
 run('admin/layout.html','admin','#layoutForm')
 run('admin/products.html','admin','#btnAdd',lambda pg:(pg.click('#btnAdd'),pg.wait_for_selector('#f_featured')))
 run('admin/inventory.html','admin','#inventoryRows tr')
 run('admin/audit.html','admin','#start',lambda pg:(pg.click('#start'),pg.wait_for_selector('#aGo')))
 run('admin/support.html','admin','#supportRows tr')
 run('admin/gst.html','admin','#gstSummary .card')
 run('admin/settings.html','admin','#save')
 run('admin/orders.html','admin','#content table')
 run('admin/purchases.html','admin','#content')
 run('admin/customers.html','admin','#content')
 run('admin/reports.html','admin','#content')
 run('admin/accounts.html','admin','#content')
 run('admin/content.html','admin','#addB')
 run('admin/staff.html','admin','#content')
 run('admin/delivery.html','admin','#content')
 run('admin/coupons.html','admin','#content')
 run('pos.html','admin','#plist .pitem')
 run('salesman.html','salesman','#plist .pitem')
 run('delivery.html','delivery','#list .dc')
 browser.close()
for x in results:print(*x)
print(f'{sum(x[2]=="PASS" for x in results)}/{len(results)} passed')
if any(x[2]!='PASS' for x in results):raise SystemExit(1)
