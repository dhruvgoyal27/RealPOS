// Admin shell: dark sidebar (desktop) + bottom nav (mobile) + page bar. Usage:
//   RP.mountAdmin("products", "Products", (el, profile) => { ... });
(function () {
  const I = d => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">${d}</svg>`;
  const ICON = {
    dashboard: I('<rect x="3" y="3" width="7" height="9" rx="1.5"/><rect x="14" y="3" width="7" height="5" rx="1.5"/><rect x="14" y="12" width="7" height="9" rx="1.5"/><rect x="3" y="16" width="7" height="5" rx="1.5"/>'),
    pos: I('<rect x="4" y="3" width="16" height="18" rx="2"/><path d="M8 7h8M8 11h2M12 11h2M16 11h0M8 15h2M12 15h2M16 15h0"/>'),
    orders: I('<path d="M6 3h12l2 4v13a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V7z"/><path d="M4 7h16M9 11h6"/>'),
    delivery: I('<path d="M3 7h11v9H3zM14 10h4l3 3v3h-7z"/><circle cx="7" cy="17.5" r="1.8"/><circle cx="17" cy="17.5" r="1.8"/>'),
    products: I('<path d="M12 3l8 4.5v9L12 21l-8-4.5v-9z"/><path d="M4 7.5l8 4.5 8-4.5M12 12v9"/>'),
    purchases: I('<path d="M4 4h2l2.4 11.2a1 1 0 0 0 1 .8h8.2a1 1 0 0 0 1-.8L20 8H7"/><circle cx="10" cy="20" r="1.2"/><circle cx="17" cy="20" r="1.2"/>'),
    audit: I('<path d="M9 4h6l1 2h3v15H5V6h3z"/><path d="M9 13l2 2 4-4"/>'),
    staff: I('<circle cx="9" cy="8" r="3.5"/><path d="M2.5 20c0-3.6 2.9-6 6.5-6s6.5 2.4 6.5 6"/><path d="M16 4.5a3.5 3.5 0 0 1 0 7M18 14.5c2 .8 3.5 2.6 3.5 5.5"/>'),
    content: I('<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M3 9h18M8 14h8"/>'),
    settings: I('<circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z"/>'),
    coupons: I('<path d="M3 9V6a1 1 0 0 1 1-1h16a1 1 0 0 1 1 1v3a3 3 0 0 0 0 6v3a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1v-3a3 3 0 0 0 0-6z"/><path d="M9 9l6 6M9.5 14.5h.01M14.5 9.5h.01"/>'),
    customers: I('<circle cx="12" cy="8" r="4"/><path d="M4 21c0-4 3.6-7 8-7s8 3 8 7"/>'),
    accounts: I('<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3 10h18M7 15h3"/>'),
    reports: I('<path d="M4 20V10M10 20V4M16 20v-8M22 20H2"/>'),
    shop: I('<path d="M4 9l1.5-5h13L20 9M4 9v11h16V9M4 9h16M10 20v-6h4v6"/>'),
    out: I('<path d="M9 4H5a1 1 0 0 0-1 1v14a1 1 0 0 0 1 1h4M16 8l4 4-4 4M20 12H9"/>')
  };
  // [key, label, href, group]
  const NAV = [
    ["dashboard", "Dashboard", "index.html", "Overview"],
    ["pos", "POS billing", "../pos.html", "Sales"],
    ["orders", "Orders", "orders.html", "Sales"],
    ["delivery", "Delivery", "delivery.html", "Sales"],
    ["coupons", "Coupons", "coupons.html", "Sales"],
    ["customers", "Customers", "customers.html", "Sales"],
    ["reports", "Reports", "reports.html", "Reports"],
    ["accounts", "Accounts", "accounts.html", "Reports"],
    ["products", "Products", "products.html", "Inventory"],
    ["purchases", "Purchases", "purchases.html", "Inventory"],
    ["inventory", "Inventory register", "inventory.html", "Inventory"],
    ["audit", "Stock audit", "audit.html", "Inventory"],
    ["staff", "Staff", "staff.html", "Administration"],
    ["content", "Content", "content.html", "Administration"],
    ["zones", "Delivery zones", "zones.html", "Administration"],
    ["layout", "Store layout", "layout.html", "Administration"],
    ["merchandising", "Store studio", "merchandising.html", "Administration"],
    ["support", "Support requests", "support.html", "Administration"],
    ["gst", "GST register", "gst.html", "Reports"],
    ["settings", "Settings", "settings.html", "Administration"]
  ];
  RP.mountAdmin = async function (active, title, render) {
    const p = await RP.guard(["admin"], "../");
    if (!p) return;
    const link = n => `<a class="${n[0] === active ? "active" : ""}" href="${n[2]}" ${n[0] === active ? 'aria-current="page"' : ""}>${ICON[n[0]]||ICON.settings}<span>${n[1]}</span></a>`;
    let side = "", g = "";
    NAV.slice().sort((a,b)=>["Overview","Sales","Inventory","Reports","Administration"].indexOf(a[3])-["Overview","Sales","Inventory","Reports","Administration"].indexOf(b[3])).forEach(n => { if (n[3] !== g) { g = n[3]; side += `<div class="grp">${g}</div>`; } side += link(n); });
    const bottom = NAV.map(n => `<a class="${n[0] === active ? "active" : ""}" href="${n[2]}">${n[1]}</a>`).join("");
    const name = p.full_name || p.email || "Admin";
    const initials = String(name).trim().split(/\s+/).slice(0, 2).map(w => w[0]).join("").toUpperCase() || "A";
    const shop = (RP.cfg && RP.cfg.SHOP_NAME) || "RealPOS";
    document.getElementById("root").innerHTML = `
      <div class="shell">
        <aside class="sidebar">
          <div class="brand"><i>${RP.esc(shop.charAt(0).toUpperCase())}</i><span>${RP.esc(shop)}</span></div>
          <nav>${side}</nav>
          <div class="foot"><a href="../index.html" target="_blank" rel="noopener">${ICON.shop}<span>View online shop</span></a><a href="#" id="signout">${ICON.out}<span>Sign out</span></a></div>
        </aside>
        <main class="main">
          <div class="pagebar">
            <div class="row"><button class="btn ghost mobile-menu" id="navToggle" aria-label="Open navigation" aria-expanded="false">☰</button><div><div class="crumb">${RP.esc(shop)} / Admin</div><h1>${RP.esc(title)}</h1></div></div>
            <div class="me"><div class="who">${RP.esc(name)}<small>Administrator</small></div><div class="av" aria-hidden="true">${RP.esc(initials)}</div>
            <a href="#" class="btn ghost mobile-out" id="signout2">Sign out</a></div>
          </div>
          <div id="content"></div>
        </main>
      </div>
      <nav class="bottomnav">${bottom}</nav>`;
    document.title = title + " · " + shop;
    const out = e => { e.preventDefault(); RP.signOut("../"); };
    document.getElementById("signout").onclick = out;
    document.getElementById("signout2").onclick = out;
    const toggle=document.getElementById("navToggle");toggle.onclick=()=>{const on=document.querySelector(".shell").classList.toggle("nav-open");toggle.setAttribute("aria-expanded",String(on));};
    try { await render(document.getElementById("content"), p); } catch(e) { document.getElementById("content").innerHTML=`<div class="card"><h2>Unable to load this module</h2><p>${RP.esc(e.message)}</p><button class="btn" id="retryModule">Retry</button></div>`;document.getElementById("retryModule").onclick=()=>location.reload(); }
  };
})();
