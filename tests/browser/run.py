"""Browser smoke tests (Chromium via Playwright) against a stand-in Supabase.
Run from the project root:   python3 -m http.server 8765   (in one terminal)
                              python3 tests/browser/run.py   (in another; needs: pip install playwright && playwright install chromium)
Env: BASE (default http://127.0.0.1:8765/), SHOTS (folder for screenshots, default system temp)."""
import sys, json, os, tempfile
HERE=os.path.dirname(os.path.abspath(__file__)); SHOTS=os.environ.get("SHOTS", tempfile.gettempdir())
from playwright.sync_api import sync_playwright
BASE=os.environ.get("BASE","http://127.0.0.1:8765/")
fake=open(os.path.join(HERE,"fake_supabase.js")).read(); cfg=open(os.path.join(HERE,"fake_config.js")).read()
results=[]; 
def check(name, ok, extra=""):
    results.append((name, bool(ok), extra)); print(("PASS " if ok else "FAIL ")+name+(f"  [{extra}]" if (extra and not ok) else ""))

with sync_playwright() as p:
    br=p.chromium.launch()
    def newpage(role=None, uid=None, w=390, h=844):
        ctx=br.new_context(viewport={"width":w,"height":h}, device_scale_factor=1, service_workers="block")
        page=ctx.new_page(); errs=[]
        page.on("pageerror", lambda e: errs.append("PAGEERROR: "+str(e)))
        page.on("console", lambda m: errs.append("CONSOLE: "+m.text) if m.type=="error" and "Failed to load resource" not in m.text and "net::ERR" not in m.text else None)
        page.on("dialog", lambda d: d.accept())
        def route(r):
            u=r.request.url
            if u.endswith("/js/config.js"): return r.fulfill(body=cfg, content_type="application/javascript")
            if "cdn.jsdelivr.net" in u: return r.fulfill(body=fake, content_type="application/javascript")
            if u.startswith(BASE): return r.continue_()
            return r.abort()
        page.route("**/*", route)
        if role: page.add_init_script(f"window.__role='{role}'; window.__uid='{uid}';")
        return page, errs
    def noerr(name, errs): check(name+": no JS errors", not errs, "; ".join(errs)[:300])

    # ---------- login ----------
    pg,errs=newpage(); pg.goto(BASE+"login.html"); pg.wait_for_selector("#formIn"); 
    check("login renders sign-in form", pg.is_visible("#formIn")); pg.click("#tabUp"); check("login: create-account tab", pg.is_visible("#formUp")); noerr("login",errs)

    # ---------- storefront (visitor) ----------
    pg,errs=newpage(); pg.goto(BASE+"index.html"); pg.wait_for_selector(".pc")
    check("store: 2 distinct products shown", len(set(pg.eval_on_selector_all(".pc [data-open]","e=>e.map(x=>x.dataset.open)")))==2)
    check("store: shop name from settings in title", "Demo Shop" in pg.title(), pg.title())
    check("store: announcement bar shown", pg.is_visible("#announce") and "Free delivery" in pg.inner_text("#announce"))
    pg.wait_for_selector("#banners:not(.hidden)", timeout=3000); check("store: banner shown, hero hidden", pg.is_hidden("#hero"))
    check("store: footer policy link", "Privacy Policy" in pg.inner_text("#footLinks"))
    check("store: whatsapp button", pg.is_visible("#wa") and "919876543210" in pg.get_attribute("#wa","href"))
    brand=pg.evaluate("getComputedStyle(document.documentElement).getPropertyValue('--brand').trim()")
    check("store: brand colour from settings applied", brand=="#0f766e", brand)
    check("store: discount shown", "off" in pg.inner_text(".pc").lower())
    pg.click("[data-add='p1']"); check("store: add to cart -> badge 1", pg.inner_text("#cartN")=="1")
    pg.click("[data-inc='p1']"); check("store: stepper + -> 2", pg.inner_text("#cartN")=="2")
    pg.click("#cartBtn"); pg.wait_for_selector("#dlgCart[open]"); check("store: cart shows subtotal", "23,600" in pg.inner_text("#cartSum"), pg.inner_text("#cartSum"))
    pg.screenshot(path=os.path.join(SHOTS,"store_mobile.png"))
    pg.click("#toCheckout"); pg.wait_for_url("**/login.html?next=index.html"); check("store: checkout asks visitor to sign in", True)
    noerr("store(visitor)",errs)

    # ---------- storefront (customer) checkout + online payment ----------
    pg,errs=newpage("customer","u-cust"); pg.goto(BASE+"index.html"); pg.wait_for_selector(".pc")
    check("store(customer): header shows My orders", "My orders" in (pg.text_content("#acct") or ""))
    pg.click("[data-add='p2']"); pg.click("#cartBtn"); pg.wait_for_selector("#dlgCart[open]"); pg.click("#toCheckout"); pg.wait_for_selector("#dlgCo[open]")
    check("checkout: COD and online options both offered", pg.locator("input[name=pay]").count()==2)
    check("checkout: delivery charge 50 under free limit", "50.00" in pg.inner_text("#coSum"), pg.inner_text("#coSum"))
    pg.check("input[name=ful][value=pickup]"); check("checkout: pickup hides address + free delivery", pg.is_hidden("#addrBox") and "Free" in pg.inner_text("#coSum"))
    pg.check("input[name=ful][value=delivery]")
    pg.fill("#co_name","Ravi"); pg.fill("#co_phone","9876543210"); pg.fill("#co_addr","12 MG Road"); pg.fill("#co_pin","411001")
    pg.check("input[name=pay][value=razorpay]"); pg.screenshot(path=os.path.join(SHOTS,"checkout_mobile.png"))
    pg.click("#coGo"); pg.wait_for_selector("#dlgOk[open]")
    calls=pg.evaluate("window.__calls"); order_call=[c for c in calls if c[1]=="place_online_order"]
    check("checkout: place_online_order called with razorpay", order_call and '"p_payment":"razorpay"' in order_call[0][2])
    check("checkout: payment failure explained, order held", "45 minutes" in pg.inner_text("#okMsg") and "gateway not configured" in pg.inner_text("#okMsg"), pg.inner_text("#okMsg"))
    noerr("store(customer)",errs)

    # ---------- my orders ----------
    pg,errs=newpage("customer","u-cust"); pg.goto(BASE+"my-orders.html"); pg.wait_for_selector(".oc")
    check("my-orders: 2 orders", pg.locator(".oc").count()==2)
    check("my-orders: Pay now only on unpaid online-payment order", pg.locator("[data-pay]").count()==1)
    pg.click("[data-v='ord1']"); pg.wait_for_selector("#dlg[open]"); check("my-orders: bill opens with bill number", "RP26000001" in pg.inner_text("#body"))
    check("my-orders: bill shows shop details from settings", "1 Demo Road, Pune" in pg.inner_text("#body"))
    noerr("my-orders",errs)

    # ---------- policy page ----------
    pg,errs=newpage(); pg.goto(BASE+"page.html?slug=privacy"); pg.wait_for_selector("h1")
    check("policy page renders heading + paragraphs", "Privacy Policy" in pg.inner_text("#doc") and pg.locator("#doc h2").count()==1 and pg.locator("#doc p").count()>=2)
    pg.goto(BASE+"page.html?slug=../../etc"); pg.wait_for_selector("#doc p"); check("policy page rejects bad slug", "not found" in pg.inner_text("#doc").lower())
    noerr("page",errs)

    # ---------- POS ----------
    for role in ["admin","salesman"]:
        pg,errs=newpage(role,"u-"+role,1280,800); pg.goto(BASE+"pos.html"); pg.wait_for_selector(".pitem")
        check(f"pos({role}): products listed", pg.locator(".pitem").count()>=2)
        check(f"pos({role}): discount box {'visible' if role=='admin' else 'hidden'}", pg.is_visible("#discRow")==(role=="admin"))
        pg.click(".pitem[data-id='p1']"); pg.click(".pitem[data-id='p1']")
        check(f"pos({role}): cart total 23,600", "23,600" in pg.inner_text("#tTot"), pg.inner_text("#tTot"))
        pg.click("#pay [data-m='upi']"); 
        if role=="admin": pg.screenshot(path=os.path.join(SHOTS,"pos_desktop.png"))
        pg.click("#charge"); pg.wait_for_selector("#dlgBill[open]")
        calls=pg.evaluate("window.__calls"); oc=[c for c in calls if c[1]=="place_order"][0]
        check(f"pos({role}): place_order source/payment", ('"p_source":"pos"' if role=="admin" else '"p_source":"salesman"') in oc[2] and '"p_payment":"upi"' in oc[2], oc[2][:200])
        txt=pg.inner_text("#billPreview"); check(f"pos({role}): bill shows number, CGST/SGST, words", "RP26000001" in txt and "CGST" in txt and "Rupees Only" in txt, txt[:200])
        noerr(f"pos({role})",errs)
    pg,errs=newpage("admin","u-admin",390,844); pg.goto(BASE+"pos.html"); pg.wait_for_selector(".pitem"); pg.click(".pitem[data-id='p2']"); pg.screenshot(path=os.path.join(SHOTS,"pos_mobile.png"))

    # ---------- admin pages ----------
    for page_name,h1,probe in [("index.html","Dashboard","Total day sale"),("products.html","Products","Phone X 128GB"),("orders.html","Orders","RP26000001"),
        ("delivery.html","Delivery","RP26000001"),("purchases.html","Purchases","Purchase bill"),("audit.html","Stock audit","Start count"),
        ("staff.html","Staff","Staff login"),("content.html","Content","Festival Sale"),("settings.html","Settings","Shop details")]:
        pg,errs=newpage("admin","u-admin",1280,800); pg.goto(BASE+"admin/"+page_name); pg.wait_for_selector("#content h1, main h1", timeout=8000)
        pg.wait_for_timeout(500)
        body=pg.inner_text("main")
        check(f"admin/{page_name}: renders '{probe}'", h1 in body and probe in body, body[:150].replace("\n"," "))
        if page_name=="index.html": pg.screenshot(path=os.path.join(SHOTS,"admin_dashboard.png"))
        if page_name=="settings.html": pg.screenshot(path=os.path.join(SHOTS,"admin_settings.png"))
        noerr(f"admin/{page_name}",errs)
    # settings save sends upsert
    pg,errs=newpage("admin","u-admin",1280,800); pg.goto(BASE+"admin/settings.html"); pg.wait_for_selector("#save"); pg.click("#save"); pg.wait_for_timeout(300)
    ups=[c for c in pg.evaluate("window.__calls") if c[1]=="upsert" and c[0]=="settings"]; check("settings: save upserts settings rows", bool(ups) and "delivery_charge" in ups[0][2])
    pg.fill("#s_shop_gstin","BADGSTIN"); pg.evaluate("window.__calls.length=0"); pg.click("#save"); pg.wait_for_timeout(200)
    check("settings: invalid GSTIN blocked", not [c for c in pg.evaluate("window.__calls") if c[1]=="upsert"])
    noerr("settings save",errs)

    # ---------- role protection ----------
    for role,url,expect in [("customer","admin/index.html","index.html"),("salesman","admin/products.html","pos.html"),("delivery","pos.html","delivery.html"),("customer","pos.html","index.html")]:
        pg,errs=newpage(role,"u-"+role); pg.goto(BASE+url); pg.wait_for_timeout(900)
        check(f"guard: {role} opening {url} is sent to {expect}", pg.url.endswith(expect), pg.url)
    pg,errs=newpage(); pg.goto(BASE+"admin/index.html"); pg.wait_for_timeout(800); check("guard: visitor sent to login", "login.html" in pg.url, pg.url)

    # ---------- delivery staff ----------
    pg,errs=newpage("delivery","u-del"); pg.goto(BASE+"delivery.html"); pg.wait_for_selector(".dc")
    check("delivery staff: sees order with call + map links", pg.locator("a[href^='tel:']").count()>=1 and pg.locator("a[href*='google.com/maps']").count()>=1)
    check("delivery staff: Delivered button on out-for-delivery order", pg.locator("[data-act='delivered']").count()==1)
    pg.click("[data-act='delivered']"); pg.wait_for_timeout(300)
    check("delivery staff: delivered calls set_delivery_status", any(c[1]=="set_delivery_status" and '"p_status":"delivered"' in c[2] for c in pg.evaluate("window.__calls")))
    pg.screenshot(path=os.path.join(SHOTS,"delivery_mobile.png")); noerr("delivery",errs)


    # ---------- banners: slide automatically, top and above footer ----------
    pg,errs=newpage(w=1100,h=800); pg.goto(BASE+"index.html"); pg.wait_for_selector(".pc"); pg.wait_for_timeout(500)
    check("banners: 3 top slides", pg.locator("#bTrack .slide").count()==3)
    check("banners: bottom banner shown above footer", pg.is_visible("#bbSec") and pg.locator("#bbTrack .slide").count()==1 and "Bottom Offer Banner" in pg.inner_text("#bbSec"))
    check("banners: bottom banner is placed before the footer", pg.evaluate("(()=>{const b=document.getElementById('bbSec'),f=document.querySelector('footer');return !!(b&&f&&(b.compareDocumentPosition(f)&Node.DOCUMENT_POSITION_FOLLOWING))})()"))
    x0=pg.evaluate("document.getElementById('bTrack').scrollLeft"); pg.mouse.move(5,5); pg.wait_for_timeout(2900)
    x1=pg.evaluate("document.getElementById('bTrack').scrollLeft")
    check("banners: top banner slid by itself after the interval", x1>x0+50, f"{x0}->{x1}")
    noerr("banners",errs)

    # ---------- coupons in the cart ----------
    pg,errs=newpage("customer","u-cust"); pg.goto(BASE+"index.html"); pg.wait_for_selector(".pc [data-add]"); pg.click(".pc [data-add='p1']")
    pg.click("#cartBtn"); pg.wait_for_selector("#dlgCart[open]"); pg.wait_for_timeout(500)
    check("coupon: public offer listed in cart", "SAVE20" in pg.inner_text("#dlgCart"))
    pg.fill("#cpnIn","wrong"); pg.click("#cpnForm button"); pg.wait_for_timeout(400)
    check("coupon: invalid code shows message", "not valid" in pg.inner_text("#dlgCart"))
    pg.fill("#cpnIn","save20"); pg.click("#cpnForm button"); pg.wait_for_timeout(500)
    txt=pg.inner_text("#dlgCart")
    check("coupon: valid code applied with discount line", "SAVE20" in txt and "20" in txt and "Coupon" in txt, txt[:300])
    pg.click("#toCheckout"); pg.wait_for_selector("#dlgCo[open]")
    check("coupon: checkout summary shows coupon discount", "Coupon" in pg.inner_text("#coSum"), pg.inner_text("#coSum"))
    pg.fill("#co_name","Ravi"); pg.fill("#co_phone","9876543210"); pg.fill("#co_addr","12 MG Road"); pg.fill("#co_pin","411001")
    pg.check("input[name=pay][value=cod]"); pg.click("#coGo"); pg.wait_for_timeout(700)
    oc=[c for c in pg.evaluate("window.__calls") if c[1]=="place_online_order"]
    check("coupon: order is placed with the coupon code", bool(oc) and '"p_coupon":"SAVE20"' in oc[0][2], str(oc)[:200])
    noerr("coupon",errs)

    # ---------- new admin pages ----------
    for page_name,probe in [("coupons.html","SAVE20"),("customers.html","Ravi"),("reports.html","Gross profit")]:
        pg,errs=newpage("admin","u-admin",w=1300,h=900); pg.goto(BASE+"admin/"+page_name); pg.wait_for_timeout(1200)
        check(f"admin/{page_name}: renders '{probe}'", probe in pg.inner_text("body"), pg.inner_text("body")[:150].replace("\n"," "))
        noerr("admin/"+page_name,errs)
    pg,errs=newpage("admin","u-admin",w=1300,h=900); pg.goto(BASE+"admin/index.html"); pg.wait_for_timeout(900)
    nav=pg.inner_text(".sidebar")
    check("admin menu links Coupons, Customers, Reports", all(w in nav for w in ["Coupons","Customers","Reports"]), nav[:200])
    pg.goto(BASE+"admin/reports.html"); pg.wait_for_timeout(800); pg.click("[data-t=purchase]"); pg.wait_for_timeout(600)
    check("reports: purchases tab shows taxable and GST", "Taxable value" in pg.inner_text("body") and "IGST" in pg.inner_text("body"))

    # ---------- purchase entry: taxable, GST, margin ----------
    pg,errs=newpage("admin","u-admin",w=1400,h=900); pg.goto(BASE+"admin/purchases.html"); pg.wait_for_selector("#newPur"); pg.wait_for_timeout(500)
    pg.click("#newPur"); pg.wait_for_selector("#dlgPurchase[open]")
    pg.fill("#pu_q","Cable"); pg.wait_for_selector("#pu_res [data-p]"); pg.click("#pu_res [data-p]")
    pg.fill("#pu_rows [data-f=qty]","10"); pg.fill("#pu_rows [data-f=rate]","100"); pg.fill("#pu_rows [data-f=disc]","10"); pg.fill("#pu_rows [data-f=gst]","18")
    pg.select_option("#pu_supply","intra"); pg.fill("#pu_other","50"); pg.wait_for_timeout(300)
    tot=pg.inner_text("#puTot")
    check("purchase entry: taxable 900 and CGST/SGST 81 each", "900.00" in tot and "CGST" in tot and "81.00" in tot, tot)
    check("purchase entry: freight and bill total 1,112", "50.00" in tot and "1,112.00" in tot, tot)
    check("purchase entry: landed cost per unit 95", "95.00" in pg.inner_text("#pu_rows .c-land"), pg.inner_text("#pu_rows .c-land"))
    pg.select_option("#pu_supply","inter"); pg.wait_for_timeout(200)
    check("purchase entry: other-state supply shows IGST 162", "IGST" in pg.inner_text("#puTot") and "162.00" in pg.inner_text("#puTot"))
    pg.select_option("#pu_incl","1"); pg.wait_for_timeout(200)
    check("purchase entry: GST-included rates give taxable 762.71", "762.71" in pg.inner_text("#puTot"), pg.inner_text("#puTot"))
    pg.select_option("#pu_incl","0"); pg.fill("#pu_inv","INV-77"); pg.screenshot(path=os.path.join(SHOTS,"purchase_entry.png"))
    pg.click("#puSave"); pg.wait_for_timeout(500)
    cp=[c for c in pg.evaluate("window.__calls") if c[1]=="create_purchase"]
    check("purchase entry: saved with rate, discount, GST, freight and supply type", bool(cp) and '"discount_pct":10' in cp[0][2] and '"gst_rate":18' in cp[0][2] and '"p_other_charges":50' in cp[0][2] and '"p_interstate":true' in cp[0][2], str(cp)[:300])
    noerr("purchase entry",errs)


    # ---------- accounts: customer dues, expenses, profit and loss ----------
    pg,errs=newpage("admin","u-admin",w=1300,h=900); pg.goto(BASE+"admin/accounts.html"); pg.wait_for_selector("#body .kpi"); pg.wait_for_timeout(300)
    t=pg.inner_text("#body")
    check("accounts: dues show total, overdue and bills", "3,600.00" in t and "1,200.00" in t and "RP26000008" in t, t[:200])
    check("accounts: late bill flagged", "28 days" in t)
    pg.click("[data-pay='ord8']"); pg.wait_for_selector("#dlgPay[open]")
    check("accounts: receive dialog prefilled with balance", pg.input_value("#pay_amt")=="1200.00")
    pg.fill("#pay_amt","500"); pg.select_option("#pay_mode","upi"); pg.click("#paySave"); pg.wait_for_timeout(400)
    rp=[c for c in pg.evaluate("window.__calls") if c[1]=="record_order_payment"]
    check("accounts: payment saved with amount and mode", bool(rp) and '"p_amount":500' in rp[0][2] and '"p_mode":"upi"' in rp[0][2], str(rp)[:200])
    pg.click("[data-t=exp]"); pg.wait_for_timeout(500)
    check("accounts: expenses listed", "shop rent" in pg.inner_text("#body") and "Rent" in pg.inner_text("#body"))
    pg.click("#addExp"); pg.wait_for_selector("#dlgExp[open]"); pg.fill("#ex_amt","750"); pg.fill("#ex_cat","Electricity"); pg.click("#exSave"); pg.wait_for_timeout(400)
    ie=[c for c in pg.evaluate("window.__calls") if c[0]=="expenses" and c[1]=="insert"]
    check("accounts: expense inserted", bool(ie) and '"category":"Electricity"' in ie[0][2] and '"amount":750' in ie[0][2], str(ie)[:200])
    pg.click("[data-t=pnl]"); pg.wait_for_timeout(500); t=pg.inner_text("#body")
    check("accounts: profit and loss shows gross, expenses and net profit", "Net profit" in t and "3,300.00" in t and "Expenses" in t and "Rent" in t, t[:250])
    pg.screenshot(path=os.path.join(SHOTS,"accounts.png")); noerr("accounts",errs)

    # ---------- products: CSV import ----------
    import tempfile
    csvp=os.path.join(tempfile.gettempdir(),"rp_import_test.csv")
    open(csvp,"w").write('name,category,unit,sku,gst_rate,mrp,price,cost,stock\n"Salt, iodised",Staples,1 kg,SALT1,0,28,25,20,100\n,Staples,,X2,18,10,9,5,1\nBad Price,Staples,,X3,18,10,abc,5,1\n')
    pg,errs=newpage("admin","u-admin",w=1300,h=900); pg.goto(BASE+"admin/products.html"); pg.wait_for_selector("#btnImport"); pg.wait_for_timeout(400)
    pg.click("#btnImport"); pg.wait_for_selector("#dlgImport[open]"); pg.set_input_files("#impFile",csvp); pg.wait_for_timeout(600)
    pv=pg.inner_text("#impPrev")
    check("import: preview counts 1 new product and 2 skipped rows with reasons", "1" in pv and "new products" in pv and "2" in pv and "name is empty" in pv and "price is not a number" in pv, pv)
    check("import: new category announced", "Staples" in pv)
    pg.click("#impGo"); pg.wait_for_timeout(900)
    ic=[c for c in pg.evaluate("window.__calls") if c[0]=="products" and c[1]=="insert"]
    check("import: product inserted with parsed values (quoted comma kept)", bool(ic) and 'Salt, iodised' in ic[0][2] and '"gst_rate":0' in ic[0][2] and '"price":25' in ic[0][2], str(ic)[:260])
    cc=[c for c in pg.evaluate("window.__calls") if c[0]=="categories" and c[1]=="insert"]
    check("import: missing category created", bool(cc) and "Staples" in cc[0][2])
    noerr("import",errs)

    # ---------- PWA files ----------
    pg,errs=newpage(); pg.goto(BASE+"index.html"); pg.wait_for_selector(".pc")
    check("pwa: manifest link injected", pg.evaluate("!!document.querySelector('link[rel=manifest]')"))
    import urllib.request
    m=json.loads(urllib.request.urlopen(BASE+"manifest.webmanifest").read()); check("pwa: manifest valid, 3 icons", len(m["icons"])==3 and all(urllib.request.urlopen(BASE+i["src"]).status==200 for i in m["icons"]))
    br.close()
failed=[r for r in results if not r[1]]
print(f"\n{len(results)-len(failed)}/{len(results)} checks passed"); sys.exit(1 if failed else 0)
