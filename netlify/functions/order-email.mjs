// Sends a purchase order to a vendor's rep from the app. Replies go to the manager who sent it, who is copied.
const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
const esc = s => String(s ?? "").replace(/[&<>"]/g, ch => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[ch]));
const isEmail = e => /^[^@\s,;]+@[^@\s,;]+\.[^@\s,;]+$/.test(String(e || "").trim());
async function asUser(token, fn, args) {
  const res = await fetch(`${process.env.SUPABASE_URL}/rest/v1/rpc/${fn}`, { method: "POST",
    headers: { apikey: process.env.SUPABASE_ANON_KEY, authorization: `Bearer ${token}`, "content-type": "application/json" }, body: JSON.stringify(args || {}) });
  if (!res.ok) return null;
  return res.json().catch(() => null);
}
export default async (req) => {
  if (req.method !== "POST") return json(405, { error: "Method not allowed" });
  let b; try { b = await req.json(); } catch { return json(400, { error: "Not valid JSON" }); }
  const token = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, ""), account = String(b?.account || "");
  const to = (Array.isArray(b?.to) ? b.to : [b?.to]).map(x => String(x || "").trim()).filter(isEmail).slice(0, 3);
  const cc = (Array.isArray(b?.cc) ? b.cc : []).map(x => String(x || "").trim()).filter(isEmail).slice(0, 4);
  const lines = (Array.isArray(b?.lines) ? b.lines : []).slice(0, 300).map(l => ({ qty: Number(l.qty) || 0, unit: String(l.unit || "case").slice(0, 20), code: String(l.code || "").slice(0, 40), name: String(l.name || "").slice(0, 160) })).filter(l => l.qty > 0 && l.name);
  if (!token || !/^[0-9a-f-]{36}$/i.test(account) || !to.length || !lines.length) return json(400, { error: "Missing the vendor's email or the items." });
  const team = await asUser(token, "team", { p_account: account });
  if (!Array.isArray(team)) return json(401, { error: "Sign in first" });
  const me = team.find(t => t.is_me);
  if (!me || !["owner", "manager"].includes(me.role)) return json(403, { error: "Only owners and managers can send orders." });
  const kitchens = await asUser(token, "my_accounts", {});
  const kitchen = String(b?.kitchen || (Array.isArray(kitchens) && (kitchens.find(k => k.id === account) || {}).name) || "Our kitchen").slice(0, 80);
  const vendor = String(b?.vendor || "").slice(0, 80), acctNo = String(b?.accountNumber || "").slice(0, 40), deliver = String(b?.deliveryText || "").slice(0, 60);
  const note = String(b?.note || "").slice(0, 1000), ref = String(b?.ref || "").slice(0, 30), sender = String(b?.senderName || String(me.email || "").split("@")[0]).slice(0, 60);
  const subject = `Order from ${kitchen}${acctNo ? " (acct " + acctNo + ")" : ""}${deliver ? ", for delivery " + deliver : ""}${ref ? " [" + ref + "]" : ""}`;
  const text = [`Hi${vendor ? " " + vendor : ""},`, "", `Please send the following for ${kitchen}${acctNo ? ", account " + acctNo : ""}${deliver ? ", for delivery " + deliver : ""}:`, "",
    ...lines.map(l => `${l.qty} ${l.unit}${l.qty === 1 ? "" : "s"}  ${l.code ? "#" + l.code + "  " : ""}${l.name}`), "", note ? "Note: " + note + "\n" : "",
    "Please reply to confirm, and let us know about any outs or substitutions.", "", "Thank you,", sender, kitchen, ref ? "Order " + ref : ""].join("\n");
  const html = `<div style="font-family:Arial,sans-serif;font-size:15px;line-height:1.5;color:#24221F;max-width:640px">
    <p>Hi${vendor ? " " + esc(vendor) : ""},</p><p>Please send the following for <b>${esc(kitchen)}</b>${acctNo ? ", account <b>" + esc(acctNo) + "</b>" : ""}${deliver ? ", for delivery <b>" + esc(deliver) + "</b>" : ""}:</p>
    <table style="border-collapse:collapse;width:100%"><thead><tr><th style="text-align:right;border-bottom:1px solid #ccc;padding:6px">Qty</th><th style="text-align:left;border-bottom:1px solid #ccc;padding:6px">Item #</th><th style="text-align:left;border-bottom:1px solid #ccc;padding:6px">Item</th></tr></thead><tbody>
    ${lines.map(l => `<tr><td style="text-align:right;padding:6px;border-bottom:1px solid #eee;white-space:nowrap"><b>${l.qty}</b> ${esc(l.unit)}${l.qty === 1 ? "" : "s"}</td><td style="padding:6px;border-bottom:1px solid #eee">${esc(l.code)}</td><td style="padding:6px;border-bottom:1px solid #eee">${esc(l.name)}</td></tr>`).join("")}
    </tbody></table>${note ? `<p><b>Note:</b> ${esc(note)}</p>` : ""}<p>Please reply to confirm, and let us know about any outs or substitutions.</p><p>Thank you,<br>${esc(sender)}<br>${esc(kitchen)}${ref ? "<br><span style=\"color:#777\">Order " + esc(ref) + "</span>" : ""}</p></div>`;
  const pm = String(process.env.POSTMARK_SERVER_TOKEN || "").trim();
  if (!pm) return json(502, { error: "Email isn't set up yet (POSTMARK_SERVER_TOKEN in Netlify).", reason: "nomail" });
  const from = process.env.ORDER_FROM || process.env.ALERT_FROM || "Kitchen orders <alerts@triplefoxllc.com>";
  const owners = team.filter(t => t.role === "owner" && t.kind !== "invite" && isEmail(t.email)).map(t => t.email);   // owners see every order that goes out
  const copy = [...new Set([me.email, ...owners, ...cc].filter(isEmail).map(x => x.toLowerCase()))].join(",");
  const res = await fetch("https://api.postmarkapp.com/email", { method: "POST", headers: { "content-type": "application/json", accept: "application/json", "X-Postmark-Server-Token": pm },
    body: JSON.stringify({ From: from, To: to.join(","), Cc: copy || undefined, ReplyTo: me.email || undefined, Subject: subject, TextBody: text, HtmlBody: html, MessageStream: "outbound" }) });
  if (!res.ok) { const t = await res.text().catch(() => ""); console.error("order email", res.status, t.slice(0, 200)); return json(502, { error: "The email service didn't send it (" + res.status + "). Try again, or copy the order instead.", reason: "mail" }); }
  const out = await res.json().catch(() => ({}));
  return json(200, { ok: true, id: out.MessageID || null, to, cc: copy ? copy.split(",") : [] });
};
export const config = { path: "/api/order-email" };
