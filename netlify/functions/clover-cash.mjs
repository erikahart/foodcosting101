// Clover cash for one day, for owners and managers in the app (Cash page).
// GET /api/clover-cash?date=YYYY-MM-DD with the person's sign-in token.
// Netlify env vars: CLOVER_API_TOKEN, CLOVER_MERCHANT_ID, SUPABASE_URL, SUPABASE_ANON_KEY.
import { cloverDay, CloverError } from "../lib/clover.mjs";
const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });

async function isManager(token) {
  const url = process.env.SUPABASE_URL, key = process.env.SUPABASE_ANON_KEY;
  if (!url || !key || !token) return false;
  const res = await fetch(`${url}/rest/v1/rpc/my_accounts`, { method: "POST", headers: { apikey: key, authorization: `Bearer ${token}`, "content-type": "application/json" }, body: "{}" });
  if (!res.ok) return false;
  const rows = await res.json().catch(() => []);
  return Array.isArray(rows) && rows.some((r) => r.role === "owner" || r.role === "manager");
}

export default async (req) => {
  const token = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
  if (!(await isManager(token))) return json(401, { error: "Only owners and managers can see Clover cash." });
  const date = new URL(req.url).searchParams.get("date") || "";
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) return json(400, { error: "Send a date like 2026-12-05." });
  try { return json(200, await cloverDay(process.env, date)); }
  catch (e) { if (e instanceof CloverError) return json(e.status, { error: e.message }); console.error("clover-cash", e); return json(502, { error: "Couldn't reach Clover. Try again in a minute." }); }
};
export const config = { path: "/api/clover-cash" };
