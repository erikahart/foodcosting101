// Clover cash for one day, for the Cash page (owners and people allowed to close out).
// GET /api/clover-cash?date=YYYY-MM-DD&account=<kitchen id> with the person's sign-in token.
// Netlify env vars: CLOVER_API_TOKEN, CLOVER_MERCHANT_ID, SUPABASE_URL, SUPABASE_ANON_KEY.
import { cloverDay, CloverError } from "../lib/clover.mjs";
const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });

// Owners, or people the owner ticked "Can do close out" for (supabase/021_close_out.sql).
async function canSee(token, account) {
  const url = process.env.SUPABASE_URL, key = process.env.SUPABASE_ANON_KEY;
  if (!url || !key || !token) return false;
  const call = (fn, args) => fetch(`${url}/rest/v1/rpc/${fn}`, { method: "POST", headers: { apikey: key, authorization: `Bearer ${token}`, "content-type": "application/json" }, body: JSON.stringify(args) });
  if (account && /^[0-9a-f-]{36}$/i.test(account)) {
    const res = await call("close_out_can", { p_account: account });
    if (res.ok) return (await res.json().catch(() => false)) === true;
  }
  // Before 021_close_out.sql is run: owners and managers, as before.
  const res = await call("my_accounts", {});
  if (!res.ok) return false;
  const rows = await res.json().catch(() => []);
  return Array.isArray(rows) && rows.some((r) => (!account || r.id === account) && (r.role === "owner" || r.role === "manager"));
}

export default async (req) => {
  const token = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
  const account = new URL(req.url).searchParams.get("account") || "";
  if (!(await canSee(token, account))) return json(401, { error: "Ask the owner to turn on close out for you." });
  const date = new URL(req.url).searchParams.get("date") || "";
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) return json(400, { error: "Send a date like 2026-12-05." });
  try { return json(200, await cloverDay(process.env, date)); }
  catch (e) { if (e instanceof CloverError) return json(e.status, { error: e.message }); console.error("clover-cash", e); return json(502, { error: "Couldn't reach Clover. Try again in a minute." }); }
};
export const config = { path: "/api/clover-cash" };
