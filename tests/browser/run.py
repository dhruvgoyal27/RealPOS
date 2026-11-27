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
    check("store: 2 products shown", pg.locator(".pc").count()==2)
    check("store: shop name from settings in title", "Demo Shop" in pg.title(), pg.title())
    check("store: announcement bar shown", pg.is_visible("#announce") and "Free delivery" in pg.inner_text("#announce"))
    pg.wait_for_selector("#banners:not(.hidden)", timeout=3000); check("store: banner shown, hero hidden", pg.is_hidden("#hero"))
    check("store: footer policy link", "Privacy Policy" in pg.inner_text("#footLinks"))
    check("store: whatsapp button", pg.is_visible("#wa") and "919876543210" in pg.get_attribute("#wa","href"))
    brand=pg.evaluate("getComputedStyle(document.documentElement).getPropertyValue('--brand').trim()")
    check("store: brand colour from settings applied", brand=="#0f766e", brand)
    check("store: discount badge", "off" in pg.inner_text(".pc"))
    pg.click("[data-add='p1']"); check("store: add to cart -> badge 1", pg.inner_text("#cartN")=="1")
    pg.click("[data-inc='p1']"); check("store: stepper + -> 2", pg.inner_text("#cartN")=="2")
    pg.click("#cartBtn"); pg.wait_for_selector("#dlgCart[open]"); check("store: cart shows subtotal", "23,600" in pg.inner_text("#cartSum"), pg.inner_text("#cartSum"))
    pg.screenshot(path=os.path.join(SHOTS,"store_mobile.png"))
    pg.click("#toCheckout"); pg.wait_for_url("**/login.html?next=index.html"); check("store: checkout asks visitor to sign in", True)
    noerr("store(visitor)",errs)

    # ---------- storefront (customer) checkout + online payment ----------
    pg,errs=newpage("customer","u-cust"); pg.goto(BASE+"index.html"); pg.wait_for_selector(".pc")
    check("store(customer): header shows My orders", "My orders" in pg.inner_text("#acct"))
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

    # ---------- PWA files ----------
    pg,errs=newpage(); pg.goto(BASE+"index.html"); pg.wait_for_selector(".pc")
    check("pwa: manifest link injected", pg.evaluate("!!document.querySelector('link[rel=manifest]')"))
    import urllib.request
    m=json.loads(urllib.request.urlopen(BASE+"manifest.webmanifest").read()); check("pwa: manifest valid, 3 icons", len(m["icons"])==3 and all(urllib.request.urlopen(BASE+i["src"]).status==200 for i in m["icons"]))
    br.close()
failed=[r for r in results if not r[1]]
print(f"\n{len(results)-len(failed)}/{len(results)} checks passed"); sys.exit(1 if failed else 0)
