// Stand-in for supabase-js used only for browser smoke tests.
(function () {
  const D = () => window.__data;
  const now = new Date().toISOString();
  window.__data = {
    profiles: [], 
    settings: [
      { key: "shop_name", value: "Demo Shop" }, { key: "brand_color", value: "#0f766e" }, { key: "announcement", value: "Free delivery over 1000" },
      { key: "razorpay_enabled", value: true }, { key: "cod_enabled", value: true }, { key: "delivery_charge", value: 50 }, { key: "free_delivery_above", value: 1000 },
      { key: "whatsapp", value: "919876543210" }, { key: "banner_interval", value: 2 }, { key: "hero_title", value: "Welcome" }, { key: "shop_address", value: "1 Demo Road, Pune" }, { key: "shop_gstin", value: "27ABCDE1234F1Z5" }
    ],
    categories: [{ id: "c1", name: "Phones", active: true, sort: 0 }, { id: "c2", name: "Cables", active: true, sort: 1 }],
    outlets: [{ id: "o1", name: "Main Outlet", active: true, created_at: now }],
    products: [
      { id: "p1", name: "Phone X 128GB", price: 11800, mrp: 14999, gst_rate: 18, image_url: null, category_id: "c1", active: true, show_online: true, sku: "PX", barcode: "111", description: "A very nice phone.", hsn: "8517", categories: { name: "Phones" }, stock: [{ qty: 10, outlet_id: "o1" }], product_costs: [{ cost: 8000 }] },
      { id: "p2", name: "USB-C Cable", price: 199, mrp: 299, gst_rate: 18, image_url: null, category_id: "c2", active: true, show_online: true, sku: "CB", barcode: "222", description: "", hsn: "8544", categories: { name: "Cables" }, stock: [{ qty: 3, outlet_id: "o1" }], product_costs: [{ cost: 60 }] }
    ],
    banners: [
      { id: "b1", image_url: "https://example.invalid/b.webp", title: "Festival Sale", subtitle: "Up to 40% off", link: "", sort: 0, active: true, position: "top" },
      { id: "b2", image_url: "https://example.invalid/b2.webp", title: "New Arrivals", subtitle: "Fresh stock", link: "", sort: 1, active: true, position: "top" },
      { id: "b3", image_url: "https://example.invalid/b3.webp", title: "Free Delivery", subtitle: "Above 1000", link: "", sort: 2, active: true, position: "top" },
      { id: "b4", image_url: "https://example.invalid/b4.webp", title: "Bottom Offer Banner", subtitle: "Above the footer", link: "", sort: 0, active: true, position: "bottom" }],
    coupons: [{ id: "cp1", code: "SAVE20", description: "Flat Rs 20 off", kind: "amount", value: 20, max_discount: null, min_order: 0, applies_to: "all", category_ids: [], product_ids: [], active: true, is_public: true, usage_limit: null, per_user_limit: 1, first_order_only: false, created_at: now }],
    pages: [{ slug: "privacy", title: "Privacy Policy", body: "# Privacy\nWe respect your data.\n\nSecond paragraph.", sort: 1, active: true, updated_at: now }],
    customers: [{ id: "cu1", name: "Ravi", phone: "9876543210", kind: "URD", state: "Maharashtra", address: "12 MG Road", user_id: "u-cust" }],
    orders: [
      { id: "ord1", bill_no: "RP26000001", source: "online", status: "out_for_delivery", subtotal: 11800, discount: 0, total: 11800, payment_mode: "cod", paid: false, created_at: now, outlet_id: "o1", fulfilment: "delivery", delivery_charge: 0, delivery_address: "12 MG Road", delivery_pincode: "411001", delivery_phone: "9876543210", delivery_name: "Ravi", assigned_to: "u-del", assigned_at: now, created_by: "u-cust", credit_days: null, cod_collected: 0,
        customers: { name: "Ravi", phone: "9876543210", kind: "URD", state: "Maharashtra", gstin: null }, order_items: [{ name: "Phone X 128GB", qty: 1, price: 11800, gst_rate: 18, line_total: 11800 }] },
      { id: "ord2", bill_no: "RP26000002", source: "online", status: "placed", subtotal: 199, discount: 0, total: 199, payment_mode: "razorpay", paid: false, created_at: now, outlet_id: "o1", fulfilment: "delivery", delivery_charge: 50, delivery_address: "5 FC Road", delivery_pincode: "411004", delivery_phone: "9000000000", delivery_name: "Asha", assigned_to: null, created_by: "u-cust", credit_days: null, cod_collected: 0,
        customers: { name: "Asha", phone: "9000000000", kind: "URD", state: "Maharashtra", gstin: null }, order_items: [{ name: "USB-C Cable", qty: 1, price: 199, gst_rate: 18, line_total: 199 }] }
    ],
    suppliers: [{ id: "s1", name: "Acme Supplies", active: true, phone: "9111111111", gstin: null, state: "Delhi" }],
    expenses: [{ id: "ex1", spent_on: "2026-11-05", category: "Rent", amount: 1200, note: "shop rent", outlet_id: null, outlets: null }], purchases: [], purchase_orders: [], po_items: [], purchase_items: [], stock_audits: [], stock_audit_items: [], stock: [], stock_moves: []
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
    check_coupon: a => String(a.p_code).toUpperCase() === "SAVE20" ? { ok: true, code: "SAVE20", discount: 20, free_delivery: false, description: "Flat Rs 20 off" } : { ok: false, message: "This coupon code is not valid" },
    list_public_coupons: () => [{ code: "SAVE20", description: "Flat Rs 20 off", kind: "amount", value: 20, max_discount: null, min_order: 0, ends_at: null }],
    report_margin: () => ({ orders: 4, units: 9, sales: 20000, cogs: 15000, profit: 5000, margin_pct: 25, discount_given: 300, coupon_discount: 120,
      by_category: [{ k: "Phones", sales: 15000, cogs: 11000, profit: 4000, margin_pct: 26.67 }], by_product: [{ k: "Phone X 128GB", sku: "PX", qty: 2, sales: 15000, cogs: 11000, profit: 4000, margin_pct: 26.67 }] }),
    report_purchases: () => ({ entries: 2, taxable: 10000, cgst: 450, sgst: 450, igst: 0, gst: 900, other_charges: 100, round_off: 0.4, total: 11000, paid: 6000, due: 5000,
      by_rate: [{ rate: 18, taxable: 5000, gst: 900 }, { rate: 0, taxable: 5000, gst: 0 }], by_supplier: [{ k: "Acme Supplies", entries: 2, taxable: 10000, gst: 900, total: 11000, due: 5000 }] }),
    admin_customers: () => [{ name: "Ravi", phone: "9876543210", orders: 3, spent: 4200, last_order: now, address: "12 MG Road", total_count: 1 }],
    create_purchase: () => "pu1",
    report_receivables: () => ({ total_due: 3600, overdue: 1200, bills: 2, ageing: { not_due: 2400, d1_30: 1200, d31_60: 0, d60_plus: 0 },
      by_customer: [{ k: "Sharma Traders", phone: "9811111111", bills: 2, due: 3600, overdue: 1200 }],
      items: [{ id: "ord9", bill_no: "RP26000009", customer: "Sharma Traders", phone: "9811111111", date: now, due_date: "2026-12-10", payable: 2400, paid: 0, due: 2400, overdue_days: 0 },
              { id: "ord8", bill_no: "RP26000008", customer: "Sharma Traders", phone: "9811111111", date: now, due_date: "2026-11-01", payable: 1500, paid: 300, due: 1200, overdue_days: 28 }] }),
    report_pnl: () => ({ sales: 20000, cogs: 15000, gross_profit: 5000, margin_pct: 25, expenses: 1700, net_profit: 3300, net_margin_pct: 16.5, by_category: [{ k: "Rent", amount: 1200 }, { k: "Salary", amount: 500 }] }),
    record_order_payment: () => 0,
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
