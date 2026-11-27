// Admin shell: sidebar (desktop) + bottom nav (mobile). Usage:
//   RP.mountAdmin("products", "Products", (el, profile) => { ... });
(function () {
  const NAV = [
    ["dashboard", "Dashboard", "index.html"],
    ["products", "Products", "products.html"],
    ["orders", "Orders", "orders.html"],
    ["delivery", "Delivery", "delivery.html"],
    ["purchases", "Purchases", "purchases.html"],
    ["audit", "Stock audit", "audit.html"],
    ["staff", "Staff", "staff.html"],
    ["content", "Content", "content.html"],
    ["settings", "Settings", "settings.html"],
    ["pos", "POS", "../pos.html"]
  ];
  RP.mountAdmin = async function (active, title, render) {
    const p = await RP.guard(["admin"], "../");
    if (!p) return;
    const side = NAV.map(n => `<a class="${n[0] === active ? "active" : ""}" href="${n[2]}">${n[1]}</a>`).join("");
    const bottom = NAV.map(n => `<a class="${n[0] === active ? "active" : ""}" href="${n[2]}">${n[1]}</a>`).join("");
    document.getElementById("root").innerHTML = `
      <div class="shell">
        <aside class="sidebar stack">
          <div class="logo" style="padding:8px 12px">Real<b>POS</b></div>
          <nav>${side}</nav>
          <a href="#" id="signout">Sign out</a>
        </aside>
        <main class="main">
          <div class="row between" style="margin-bottom:12px">
            <h1 style="margin:0">${RP.esc(title)}</h1>
            <div class="row"><span class="badge">${RP.esc(p.full_name || p.email)}</span>
            <a href="#" class="btn ghost" id="signout2" style="min-height:36px;padding:0 12px">Sign out</a></div>
          </div>
          <div id="content"></div>
        </main>
      </div>
      <nav class="bottomnav">${bottom}</nav>`;
    const out = e => { e.preventDefault(); RP.signOut("../"); };
    document.getElementById("signout").onclick = out;
    document.getElementById("signout2").onclick = out;
    await render(document.getElementById("content"), p);
  };
})();
