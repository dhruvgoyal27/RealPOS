// Shared bill renderer: RP.billHTML(order, outlets)
(function () {
  function words(n) {
    const a = ["", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten", "Eleven", "Twelve", "Thirteen", "Fourteen", "Fifteen", "Sixteen", "Seventeen", "Eighteen", "Nineteen"];
    const b = ["", "", "Twenty", "Thirty", "Forty", "Fifty", "Sixty", "Seventy", "Eighty", "Ninety"];
    const two = x => x < 20 ? a[x] : b[Math.floor(x / 10)] + (x % 10 ? " " + a[x % 10] : "");
    const three = x => (x >= 100 ? a[Math.floor(x / 100)] + " Hundred" + (x % 100 ? " " : "") : "") + (x % 100 ? two(x % 100) : "");
    let r = Math.floor(n), out = "";
    const cr = Math.floor(r / 1e7); r %= 1e7; const lk = Math.floor(r / 1e5); r %= 1e5; const th = Math.floor(r / 1e3); r %= 1e3;
    if (cr) out += three(cr) + " Crore "; if (lk) out += two(lk) + " Lakh "; if (th) out += two(th) + " Thousand "; if (r) out += three(r);
    return (out.trim() || "Zero") + " Rupees Only";
  }
  function billHTML(o, outlets) {
    const cfg = RP.cfg, esc = RP.esc;
    const dc = Number(o.delivery_charge || 0), payable = Number(o.total) + dc;
    const cu = o.invoice_gstin ? {name:o.invoice_name,gstin:o.invoice_gstin,state:o.invoice_state,kind:"RD",phone:o.delivery_phone} : o.customers, outlet = outlets.find(x => x.id === o.outlet_id);
    const intra = !cu || !cu.state || cu.state.trim().toLowerCase() === cfg.SHOP_STATE.toLowerCase();
    const ratio = Number(o.subtotal) ? Number(o.total) / Number(o.subtotal) : 1;
    let taxable = 0, tax = 0;
    const lines = o.order_items.map((it, i) => {
      const net = it.line_total * ratio, base = net / (1 + it.gst_rate / 100), gst = net - base;
      taxable += base; tax += gst;
      return `<tr><td>${i + 1}</td><td>${esc(it.name)}</td><td class="r">${it.qty}</td><td class="r">${Number(it.price).toFixed(2)}</td>
        <td class="r">${it.gst_rate}%</td><td class="r">${net.toFixed(2)}</td></tr>`;
    }).join("");
    const gstRows = intra
      ? `<tr><td>CGST</td><td class="r">${(tax / 2).toFixed(2)}</td></tr><tr><td>SGST</td><td class="r">${(tax / 2).toFixed(2)}</td></tr>`
      : `<tr><td>IGST</td><td class="r">${tax.toFixed(2)}</td></tr>`;
    return `<div class="bill">
      <h2>${esc(cfg.SHOP_NAME)}</h2>
      <div class="c">${esc(cfg.SHOP_ADDRESS)}<br>Ph: ${esc(cfg.SHOP_PHONE)} · GSTIN: ${esc(cfg.SHOP_GSTIN)}</div>
      <div class="c" style="margin:8px 0;font-weight:700">${cu && cu.kind === "RD" ? "TAX INVOICE" : "BILL OF SUPPLY / INVOICE"}</div>
      <table style="margin-bottom:8px"><tr><td><b>Bill no:</b> ${esc(o.bill_no)}</td><td class="r"><b>Date:</b> ${new Date(o.created_at).toLocaleString("en-IN")}</td></tr>
      <tr><td><b>Customer:</b> ${esc(cu ? cu.name : "Walk-in")}${cu && cu.phone ? " · " + esc(cu.phone) : ""}${cu && cu.gstin ? "<br>GSTIN: " + esc(cu.gstin) : ""}</td>
      <td class="r"><b>Outlet:</b> ${esc(outlet ? outlet.name : "")}<br><b>Place of supply:</b> ${esc(cu && cu.state ? cu.state : cfg.SHOP_STATE)}</td></tr></table>
      ${o.delivery_address ? `<p style="margin:0 0 6px"><b>Deliver to:</b> ${esc(o.delivery_address)}${o.delivery_pincode ? " - " + esc(o.delivery_pincode) : ""}</p>` : ""}<table><thead><tr><th>#</th><th>Item</th><th class="r">Qty</th><th class="r">Rate</th><th class="r">GST</th><th class="r">Amount</th></tr></thead><tbody>${lines}</tbody></table>
      <table style="width:260px;margin:8px 0 0 auto"><tr><td>Subtotal</td><td class="r">${Number(o.subtotal).toFixed(2)}</td></tr>
      ${Number(o.discount) ? `<tr><td>Discount</td><td class="r">-${Number(o.discount).toFixed(2)}</td></tr>` : ""}
      <tr><td>Taxable value</td><td class="r">${taxable.toFixed(2)}</td></tr>${gstRows}
      <tr><td><b>Total</b></td><td class="r"><b>${RP.inr(o.total)}</b></td></tr>${dc ? `<tr><td>Delivery charge</td><td class="r">${dc.toFixed(2)}</td></tr><tr><td><b>Payable</b></td><td class="r"><b>${RP.inr(payable)}</b></td></tr>` : ""}</table>
      <p style="margin:8px 0 0"><b>${words(payable)}</b></p>
      <p style="margin:4px 0 0">Payment: ${esc(o.payment_mode.toUpperCase())}${o.payment_mode === "credit" ? " · due in " + o.credit_days + " days" : ""}${o.payment_mode === "cod" ? (o.paid ? " · Cash received" : " · To be collected") : ""}${o.payment_mode === "razorpay" ? (o.paid ? " · Paid online" : " · Payment pending") : ""} · Prices include GST</p>
      <p class="c" style="margin-top:12px">Thank you for shopping with us!</p></div>`;
  }

  RP.billHTML = billHTML;
})();
