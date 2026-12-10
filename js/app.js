// RealPOS shared helpers (plain script, exposes window.RP)
(function () {
  // Site root, worked out from this script's own URL (works on GitHub Pages sub-paths too)
  const ROOT = ((document.currentScript && document.currentScript.src) || "").replace(/js\/app\.js(\?.*)?$/, "");
  const cfg = window.RP_CONFIG || {};
  const configured = cfg.SUPABASE_URL && !cfg.SUPABASE_URL.includes("YOUR-PROJECT");
  const db = configured && window.supabase
    ? window.supabase.createClient(cfg.SUPABASE_URL, cfg.SUPABASE_ANON_KEY)
    : null;

  // Where each role lands after login (paths relative to site root)
  const HOME = { staff:"staff-workspace.html", admin: "admin/index.html", salesman: "salesman.html", delivery: "delivery.html", customer: "index.html" };

  // ---------- Brand colour (editable by admin in Settings) ----------
  const hexOk = c => /^#[0-9a-fA-F]{6}$/.test(c || "");
  function applyBrand(c) {
    if (!hexOk(c)) return;
    const st = document.documentElement.style;
    st.setProperty("--brand", c);
    st.setProperty("--shop-accent",c);
    st.setProperty("--brand-d", "color-mix(in srgb, " + c + " 82%, #000)");
    st.setProperty("--brand-l", "color-mix(in srgb, " + c + " 13%, var(--surface))");
  }
  try { applyBrand(localStorage.getItem("rp_brand")); } catch (e) {}   // instant, no colour flash

  // ---------- Settings (shop details, delivery rules, texts) ----------
  const S = {};
  function applySettings(rows) {
    rows.forEach(r => (S[r.key] = r.value));
    const map = { shop_name: "SHOP_NAME", shop_address: "SHOP_ADDRESS", shop_phone: "SHOP_PHONE", shop_gstin: "SHOP_GSTIN", shop_state: "SHOP_STATE" };
    Object.keys(map).forEach(k => { if (typeof S[k] === "string" && S[k].trim()) cfg[map[k]] = S[k].trim(); });
    if (hexOk(S.brand_color)) { applyBrand(S.brand_color); try { localStorage.setItem("rp_brand", S.brand_color); } catch (e) {} }
  }
  const settingsReady = db
    ? Promise.resolve(db.from("settings").select("key,value")).then(r => applySettings((r && r.data) || [])).catch(() => {})
    : Promise.resolve();

  const RP = {
    db, configured, cfg, ROOT,
    settings: S,
    settingsReady,

    esc(s) {
      return String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
    },
    inr(n) {
      return "₹" + Number(n || 0).toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
    },
    toast(msg, isErr) {
      let t = document.getElementById("toast");
      if (!t) { t = document.createElement("div"); t.id = "toast"; document.body.appendChild(t); }
      t.textContent = msg;
      t.className = "show" + (isErr ? " err" : "");
      clearTimeout(t._h);
      t._h = setTimeout(() => (t.className = ""), 3200);
    },

    async profile() {
      if (!db) return null;
      const { data: { session } } = await db.auth.getSession();
      if (!session) return null;
      const { data } = await db.from("profiles").select("*").eq("id", session.user.id).single();
      return data ? { ...data, email: session.user.email } : null;
    },

    // Call at top of a protected page. roles = allowed roles. base = path back to site root ("" or "../")
    async guard(roles, base = "") {
      if (!db) { location.replace(base + "login.html"); return null; }
      await settingsReady;
      const p = await RP.profile();
      if (!p || !p.active) { location.replace(base + "login.html"); return null; }
      if (roles && !roles.includes(p.role)) { location.replace(base + (HOME[p.role] || "login.html")); return null; }
      return p;
    },

    home(role) { return HOME[role] || "index.html"; },

    async signOut(base = "") {
      if (db) await db.auth.signOut();
      location.replace(base + "login.html");
    }
  };
  window.RP = RP;

  // ---------- Installable app + offline shell ----------
  try {
    const l = document.createElement("link"); l.rel = "manifest"; l.href = ROOT + "manifest.webmanifest"; document.head.appendChild(l);
    if (!document.querySelector('meta[name="theme-color"]')) {
      const m = document.createElement("meta"); m.name = "theme-color"; m.content = "#4f46e5"; document.head.appendChild(m);
    }
    if ("serviceWorker" in navigator && /^https?:$/.test(location.protocol) && ROOT) navigator.serviceWorker.register(ROOT + "sw.js").catch(() => {});
  } catch (e) {}
  window.addEventListener("offline", () => RP.toast("You are offline. Sales and changes cannot be saved until you reconnect.", true));
  window.addEventListener("online", () => RP.toast("Back online"));
})();
