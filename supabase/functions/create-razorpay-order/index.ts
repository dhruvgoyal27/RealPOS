// Supabase Edge Function: create-razorpay-order
// Called by the shop when a signed-in customer pays an order online.
// The AMOUNT always comes from the database, never from the browser.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.52.0";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown) =>
  new Response(JSON.stringify(body), { status: 200, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const url = Deno.env.get("SUPABASE_URL")!;
    const asUser = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
      global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } },
    });
    const { data: { user } } = await asUser.auth.getUser();
    if (!user) return json({ error: "Please sign in again." });

    const { order_id } = await req.json();
    const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const { data: o } = await admin.from("orders").select("*").eq("id", order_id).maybeSingle();
    if (!o || o.created_by !== user.id) return json({ error: "Order not found." });
    if (o.payment_mode !== "razorpay" || o.paid || o.status !== "placed") {
      return json({ error: "This order cannot be paid online (it may be paid or expired)." });
    }

    const amount = Math.round((Number(o.total) + Number(o.delivery_charge || 0)) * 100); // paise
    const keyId = Deno.env.get("RAZORPAY_KEY_ID")!;
    const keySecret = Deno.env.get("RAZORPAY_KEY_SECRET")!;
    const r = await fetch("https://api.razorpay.com/v1/orders", {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: "Basic " + btoa(`${keyId}:${keySecret}`) },
      body: JSON.stringify({ amount, currency: "INR", receipt: o.bill_no, notes: { order_id: o.id } }),
    });
    const rz = await r.json();
    if (!r.ok) return json({ error: rz?.error?.description || "The payment gateway refused the request." });

    await admin.from("orders").update({ razorpay_order_id: rz.id }).eq("id", o.id);
    return json({ key_id: keyId, razorpay_order_id: rz.id, amount });
  } catch (_e) {
    return json({ error: "Something went wrong. Please try again." });
  }
});
