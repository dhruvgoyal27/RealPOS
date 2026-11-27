// Supabase Edge Function: razorpay-webhook
// Safety net: Razorpay calls this server-to-server when an order is paid, even if the customer closed
// the browser before the shop could confirm it. Deploy with:  supabase functions deploy razorpay-webhook --no-verify-jwt
// In the Razorpay dashboard add a webhook to this function's URL for the event "order.paid"
// and put the webhook secret you choose into the RAZORPAY_WEBHOOK_SECRET function secret.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.52.0";

async function hmacHex(secret: string, message: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(message));
  return [...new Uint8Array(sig)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
function sameText(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("Method not allowed", { status: 405 });
  const body = await req.text();
  const signature = req.headers.get("x-razorpay-signature") ?? "";
  const expected = await hmacHex(Deno.env.get("RAZORPAY_WEBHOOK_SECRET")!, body);
  if (!sameText(expected, signature)) return new Response("Invalid signature", { status: 401 });

  let ev: any;
  try { ev = JSON.parse(body); } catch { return new Response("Bad request", { status: 400 }); }
  if (ev.event !== "order.paid") return new Response("ignored", { status: 200 });

  const orderEntity = ev.payload?.order?.entity;
  const paymentEntity = ev.payload?.payment?.entity;
  const orderId = orderEntity?.notes?.order_id;           // our order id, set when the Razorpay order was created
  if (!orderId || !paymentEntity?.id) return new Response("ignored", { status: 200 });

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const { data: o } = await admin.from("orders").select("id,total,delivery_charge,paid").eq("id", orderId).maybeSingle();
  if (!o) return new Response("order not found", { status: 200 });

  const expectedPaise = Math.round((Number(o.total) + Number(o.delivery_charge || 0)) * 100);
  if (Number(orderEntity.amount_paid) >= expectedPaise && !o.paid) {
    // Recorded as paid even if the order was already auto-cancelled: the admin then sees "Refund due".
    await admin.from("orders").update({ paid: true, razorpay_payment_id: paymentEntity.id }).eq("id", o.id);
  }
  return new Response("ok", { status: 200 });
});
