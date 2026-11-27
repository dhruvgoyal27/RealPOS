// Online payment helper (Razorpay). Used by the storefront and "My orders".
// The secret key never touches the browser: amounts and signatures are handled by Supabase Edge Functions.
(function () {
  function loadCheckout() {
    if (window.Razorpay) return Promise.resolve();
    return new Promise((resolve, reject) => {
      const s = document.createElement("script");
      s.src = "https://checkout.razorpay.com/v1/checkout.js";
      s.onload = resolve;
      s.onerror = () => reject(new Error("Could not load the payment window. Check your internet connection."));
      document.head.appendChild(s);
    });
  }

  // Resolves true when paid, false if the customer closed the window or payment failed.
  // Throws an Error with a readable message when the payment could not be started.
  RP.payOrder = async function (orderId, prefill) {
    const db = RP.db;
    const c = await db.functions.invoke("create-razorpay-order", { body: { order_id: orderId } });
    if (c.error) throw new Error("Could not start the payment. Please try again from My orders.");
    if (c.data && c.data.error) throw new Error(c.data.error);
    await loadCheckout();
    return new Promise(resolve => {
      let done = false, verifying = false;
      const finish = v => { if (!done) { done = true; resolve(v); } };
      const rz = new window.Razorpay({
        key: c.data.key_id, amount: c.data.amount, currency: "INR", order_id: c.data.razorpay_order_id,
        name: RP.cfg.SHOP_NAME, description: "Order payment", prefill: prefill || {},
        theme: { color: (RP.settings && RP.settings.brand_color) || "#4f46e5" },
        handler: async resp => {
          verifying = true;
          const v = await db.functions.invoke("razorpay-verify", { body: resp });
          finish(!v.error && !!(v.data && v.data.ok));
        },
        modal: { ondismiss: () => { if (!verifying) finish(false); } }
      });
      rz.on("payment.failed", () => {});
      rz.open();
    });
  };
})();
