// Owner view: pull fixed bills and payroll from the Fox Den financial dashboard.
// The browser never sees the feed key; only owners and managers of the linked kitchen get an answer.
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
  if (!me || me.role !== "owner") return json(403, { error: "Only owners can see this." });

  const url = (process.env.FINANCE_DASHBOARD_URL || "").trim().replace(/\/+$/, ""), key = process.env.OWNER_FEED_KEY, only = (process.env.OWNER_FEED_ACCOUNT || "").trim();
  if (!url || !key || !only) return json(409, { error: "The financial dashboard isn't linked yet.", reason: "notlinked", account });
  if (only.toLowerCase() !== account.toLowerCase()) return json(409, { error: "The financial dashboard is linked to a different kitchen.", reason: "otherkitchen", account });

  let res;
  try { res = await fetch(url + "/api/owner-feed", { headers: { "x-feed-key": key }, signal: AbortSignal.timeout(10000) }); }
  catch { return json(502, { error: "Couldn't reach the financial dashboard.", reason: "unreachable" }); }
  const data = await res.json().catch(() => ({}));
  if (res.status === 404) return json(502, { error: "The financial dashboard needs its latest update.", reason: "olddash" });
  if (res.status === 403 || res.status === 503) return json(502, { error: "The feed key doesn't match on the two sites.", reason: "badkey" });
  if (!res.ok || !data.ok) return json(502, { error: data.error || "The financial dashboard had a problem.", reason: "dash" });
  return json(200, { ok: true, billsSaved: !!data.billsSaved, updatedAt: data.updatedAt || null,
    fixed: (data.fixed || []).slice(0, 60).map(x => ({ name: String(x.name || "").slice(0, 80), category: String(x.category || ""), monthly: Number(x.monthly) || 0 })),
    payrollMonthly: Number(data.payrollMonthly) || 0 });
};
export const config = { path: "/api/owner-feed" };
