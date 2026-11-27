// Stand-in for supabase-js used only for browser smoke tests.
(function () {
  const D = () => window.__data;
  const now = new Date().toISOString();
  window.__data = {
    profiles: [], 
    settings: [
      { key: "shop_name", value: "Demo Shop" }, { key: "brand_color", value: "#0f766e" }, { key: "announcement", value: "Free delivery over 1000" },
      { key: "razorpay_enabled", value: true }, { key: "cod_enabled", value: true }, { key: "delivery_charge", value: 50 }, { key: "free_delivery_above", value: 1000 },
      { key: "whatsapp", value: "919876543210" }, { key: "hero_title", value: "Welcome" }, { key: "shop_address", value: "1 Demo Road, Pune" }, { key: "shop_gstin", value: "27ABCDE1234F1Z5" }
    ],
    categories: [{ id: "c1", name: "Phones", active: true, sort: 0 }, { id: "c2", name: "Cables", active: true, sort: 1 }],
    outlets: [{ id: "o1", name: "Main Outlet", active: true, created_at: now }],
    products: [
      { id: "p1", name: "Phone X 128GB", price: 11800, mrp: 14999, gst_rate: 18, image_url: null, category_id: "c1", active: true, show_online: true, sku: "PX", barcode: "111", description: "A very nice phone.", hsn: "8517", categories: { name: "Phones" }, stock: [{ qty: 10, outlet_id: "o1" }], product_costs: [{ cost: 8000 }] },
      { id: "p2", name: "USB-C Cable", price: 199, mrp: 299, gst_rate: 18, image_url: null, category_id: "c2", active: true, show_online: true, sku: "CB", barcode: "222", description: "", hsn: "8544", categories: { name: "Cables" }, stock: [{ qty: 3, outlet_id: "o1" }], product_costs: [{ cost: 60 }] }
    ],
    banners: [{ id: "b1", image_url: "https://example.invalid/b.webp", title: "Festival Sale", subtitle: "Up to 40% off", link: "", sort: 0, active: true }],
    pages: [{ slug: "privacy", title: "Privacy Policy", body: "# Privacy\nWe respect your data.\n\nSecond paragraph.", sort: 1, active: true, updated_at: now }],
    customers: [{ id: "cu1", name: "Ravi", phone: "9876543210", kind: "URD", state: "Maharashtra", address: "12 MG Road", user_id: "u-cust" }],
    orders: [
      { id: "ord1", bill_no: "RP26000001", source: "online", status: "out_for_delivery", subtotal: 11800, discount: 0, total: 11800, payment_mode: "cod", paid: false, created_at: now, outlet_id: "o1", fulfilment: "delivery", delivery_charge: 0, delivery_address: "12 MG Road", delivery_pincode: "411001", delivery_phone: "9876543210", delivery_name: "Ravi", assigned_to: "u-del", assigned_at: now, created_by: "u-cust", credit_days: null, cod_collected: 0,
        customers: { name: "Ravi", phone: "9876543210", kind: "URD", state: "Maharashtra", gstin: null }, order_items: [{ name: "Phone X 128GB", qty: 1, price: 11800, gst_rate: 18, line_total: 11800 }] },
      { id: "ord2", bill_no: "RP26000002", source: "online", status: "placed", subtotal: 199, discount: 0, total: 199, payment_mode: "razorpay", paid: false, created_at: now, outlet_id: "o1", fulfilment: "delivery", delivery_charge: 50, delivery_address: "5 FC Road", delivery_pincode: "411004", delivery_phone: "9000000000", delivery_name: "Asha", assigned_to: null, created_by: "u-cust", credit_days: null, cod_collected: 0,
        customers: { name: "Asha", phone: "9000000000", kind: "URD", state: "Maharashtra", gstin: null }, order_items: [{ name: "USB-C Cable", qty: 1, price: 199, gst_rate: 18, line_total: 199 }] }
    ],
    suppliers: [{ id: "s1", name: "Acme Supplies", active: true, phone: "9111111111", gstin: null }],
    purchases: [], purchase_orders: [], po_items: [], purchase_items: [], stock_audits: [], stock_audit_items: [], stock: [], stock_moves: []
  };
  window.__rpc = {
    place_order: () => "ord1",
    place_online_order: () => "ord2",
    store_stock: () => [{ product_id: "p1", qty: 10 }, { product_id: "p2", qty: 3 }],
    report_daily: () => ({ total: 25000, orders: 12, cancelled_count: 1, cancelled_amount: 500, profit: 4200,
      by_source: [{ k: "pos", orders: 6, amount: 14000 }, { k: "online", orders: 4, amount: 9000 }, { k: "salesman", orders: 2, amount: 2000 }],
      by_payment: [{ k: "cash", orders: 5, amount: 10000 }, { k: "upi", orders: 7, amount: 15000 }],
      by_category: [{ k: "Phones", qty: 3, amount: 21000 }, { k: "Cables", qty: 20, amount: 4000 }],
      top_products: [{ k: "Phone X 128GB", qty: 3, amount: 21000 }] }),
    report_averages: () => ({ prev_day: 20000, month_total: 300000, month_avg_daily: 12500, last_month_total: 280000, last_month_avg_daily: 9000, fy_total: 2500000, fy_avg_daily: 10000, fy_avg_monthly: 300000, best_day: { day: "2026-11-02", amount: 60000 }, fy_start: "2026-04-01" }),
    release_unpaid: () => 0
  };
  window.__fn = { "create-razorpay-order": () => ({ error: "Test: payment gateway not configured." }), "razorpay-verify": () => ({ ok: false }) };
  window.__calls = [];

  function builder(table) {
    const st = { table, mode: "select" };
    const rows = () => (D()[table] || []);
    const result = () => {
      const r = rows();
      if (st.single) return { data: r[0] || null, error: r[0] ? null : (st.maybe ? null : { message: "not found" }), count: r.length };
      return { data: r, error: null, count: r.length };
    };
    const b = new Proxy({}, {
      get(_, k) {
        if (k === "then") return (res, rej) => Promise.resolve(result()).then(res, rej);
        if (k === "single") return () => { st.single = true; return b; };
        if (k === "maybeSingle") return () => { st.single = true; st.maybe = true; return b; };
        if (["insert", "update", "delete", "upsert"].includes(k)) return (...a) => { window.__calls.push([table, k, JSON.stringify(a[0] || null)]); st.mode = k; return b; };
        return () => b;   // select, eq, in, neq, gte, lt, or, order, range, limit, ilike, not, is, ...
      }
    });
    return b;
  }
  const client = {
    auth: {
      getSession: async () => (window.__role ? { data: { session: { user: { id: window.__uid, email: window.__role + "@demo.in" } } } } : { data: { session: null } }),
      signInWithPassword: async () => ({ data: {}, error: null }), signUp: async () => ({ data: { session: null, user: { id: "x" } }, error: null }), signOut: async () => ({})
    },
    from: t => {
      if (t === "profiles" && window.__role && !D().__p) D().profiles = [{ id: window.__uid, role: window.__role, active: true, full_name: "Test " + window.__role, outlet_id: "o1", phone: "9" }];
      return builder(t);
    },
    rpc: async (n, a) => { window.__calls.push(["rpc", n, JSON.stringify(a || null)]); const f = window.__rpc[n]; return { data: f ? f(a) : null, error: null }; },
    functions: { invoke: async (n, o) => { window.__calls.push(["fn", n, JSON.stringify(o || null)]); const f = window.__fn[n]; return { data: f ? f(o) : null, error: null }; } }
  };
  window.supabase = { createClient: () => client };
})();
