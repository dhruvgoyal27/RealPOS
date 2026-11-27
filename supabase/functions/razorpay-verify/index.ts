// Supabase Edge Function: razorpay-verify
// Called by the shop right after the customer pays. Checks Razorpay's signature with the secret key,
// then marks the order paid. (The webhook function is the safety net if the customer closes the page.)
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.52.0";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown) =>
  new Response(JSON.stringify(body), { status: 200, headers: { ...cors, "Content-Type": "application/json" } });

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
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const url = Deno.env.get("SUPABASE_URL")!;
    const asUser = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
      global: { headers: { Authorization: req.headers.get("Authorization") ?? "" } },
    });
    const { data: { user } } = await asUser.auth.getUser();
    if (!user) return json({ ok: false, error: "Please sign in again." });

    const { razorpay_order_id, razorpay_payment_id, razorpay_signature } = await req.json();
    if (!razorpay_order_id || !razorpay_payment_id || !razorpay_signature) return json({ ok: false, error: "Missing payment details." });

    const expected = await hmacHex(Deno.env.get("RAZORPAY_KEY_SECRET")!, `${razorpay_order_id}|${razorpay_payment_id}`);
    if (!sameText(expected, String(razorpay_signature))) return json({ ok: false, error: "Payment could not be verified." });

    const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
    const { data: o } = await admin.from("orders").select("id,created_by,paid").eq("razorpay_order_id", razorpay_order_id).maybeSingle();
    if (!o || o.created_by !== user.id) return json({ ok: false, error: "Order not found." });
    if (!o.paid) {
      await admin.from("orders").update({ paid: true, razorpay_payment_id }).eq("id", o.id);
    }
    return json({ ok: true });
  } catch (_e) {
    return json({ ok: false, error: "Something went wrong." });
  }
});
