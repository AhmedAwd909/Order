// دالة Supabase Edge Function: تقرأ الرسائل المعلّقة وترسلها عبر WhatsApp Cloud API بقوالب معتمدة
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
const json = (b: unknown) => new Response(JSON.stringify(b), { headers: { ...cors, "Content-Type": "application/json" } });

function normPhone(raw: string | null, cc: string) {
  let d = (raw || "").replace(/\D/g, "");
  if (!d) return null;
  if (d.startsWith("00")) d = d.slice(2);
  else if (d.startsWith("0")) d = cc + d.slice(1);
  return d.length >= 10 && d.length <= 15 ? d : null;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const token = Deno.env.get("WA_TOKEN"), pid = Deno.env.get("WA_PHONE_ID");
  const ver = Deno.env.get("WA_API_VERSION") || "v23.0", cc = Deno.env.get("WA_DEFAULT_CC") || "20";
  if (!token || !pid) return json({ sent: 0, failed: 0, note: "واتساب غير مفعّل بعد (لم يتم ضبط WA_TOKEN و WA_PHONE_ID)" });

  // الرسائل الأقدم من 24 ساعة لا تُرسل حتى لا تصل متأخرة
  await sb.from("notifications").update({ status: "expired" }).eq("status", "pending").lt("created_at", new Date(Date.now() - 864e5).toISOString());
  const { data } = await sb.from("notifications").select("*").eq("status", "pending").not("template", "is", null).order("id").limit(20);

  let sent = 0, failed = 0;
  for (const n of data || []) {
    const { data: claimed } = await sb.from("notifications").update({ status: "sending" }).eq("id", n.id).eq("status", "pending").select("id");
    if (!claimed?.length) continue;
    const to = normPhone(n.phone, cc);
    if (!to) { await sb.from("notifications").update({ status: "failed", error: "رقم الهاتف غير صالح" }).eq("id", n.id); failed++; continue; }
    const parameters = (n.params || []).map((v: unknown) => ({ type: "text", text: String(v ?? "").replace(/[\n\t]+/g, " ").replace(/ {2,}/g, " ").trim() || "-" }));
    const r = await fetch(`https://graph.facebook.com/${ver}/${pid}/messages`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        messaging_product: "whatsapp", to, type: "template",
        template: { name: n.template, language: { code: "ar" }, components: parameters.length ? [{ type: "body", parameters }] : [] },
      }),
    });
    const j = await r.json().catch(() => ({}));
    if (r.ok) {
      await sb.from("notifications").update({ status: "sent", sent_at: new Date().toISOString(), wa_message_id: j.messages?.[0]?.id ?? null }).eq("id", n.id);
      sent++;
    } else {
      await sb.from("notifications").update({ status: "failed", error: String(j.error?.message ?? "خطأ غير معروف").slice(0, 300) }).eq("id", n.id);
      failed++;
    }
  }
  return json({ sent, failed });
});
