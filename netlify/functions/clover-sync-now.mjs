// "Sync now" in the app: an owner or manager pulls sales from Clover for their kitchen right away.
import { rpc } from "../lib/db.mjs";
import { syncLink } from "../lib/clover.mjs";
const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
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
  if (!token || !/^[0-9a-f-]{36}$/i.test(account)) return json(400, { error: "Missing details" });
  const team = await asUser(token, "team", { p_account: account });
  if (!Array.isArray(team)) return json(401, { error: "Sign in first" });
  const me = team.find(t => t.is_me);
  if (!me || !["owner", "manager"].includes(me.role)) return json(403, { error: "Only owners and managers can sync sales." });
  let links = [];
  try { links = await rpc(process.env, "clover_links_due", {}) || []; } catch (e) { return json(500, { error: "The Clover tables aren't set up yet. Run supabase/020_clover_orders.sql.", reason: e.reason }); }
  const link = links.find(l => l.account_id === account);
  if (!link) return json(404, { error: "Clover isn't connected for this kitchen yet.", reason: "notlinked" });
  try { const r = await syncLink(process.env, link, { maxDays: 7 }); return json(200, { ok: true, ...r }); }
  catch (e) { return json(502, { error: e.message, reason: e.reason || "clover" }); }
};
export const config = { path: "/api/clover-sync" };
