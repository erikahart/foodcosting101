// Close the night from the staff phone app: closing checklist status + drawer count, checked against Clover.
// Only phones of people the owner picked (Settings & team > Staff > "+ close out"). Auth = the phone's own
// device token from its staff app link (set up with their PIN). Data: supabase/021_close_out.sql.
// POST /api/cash-night { device, action: "can" | "status" | "save", day, data }
// Netlify env vars: SUPABASE_URL, SUPABASE_SECRET_KEY, CLOVER_API_TOKEN, CLOVER_MERCHANT_ID.
import { rpc } from "../lib/db.mjs";
import { cloverDay, cloverReady, localDay, addDays } from "../lib/clover.mjs";

const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
const DEN = { c100: 100, c50: 50, c20: 20, c10: 10, c5: 5, c1: 1, q: 0.25, d: 0.1, nk: 0.05, p: 0.01 };
const r2 = (v) => Math.round(v * 100) / 100;
const money = (v) => { const x = Number(v); return Number.isFinite(x) && x >= 0 && x <= 1e6 ? r2(x) : 0; };
const norm = (s) => String(s || "").toLowerCase().replace(/[^a-z0-9 ]+/g, " ").replace(/\s+/g, " ").trim();

export default async (req) => {
  if (req.method !== "POST") return json(405, { error: "Method not allowed" });
  let b; try { b = await req.json(); } catch { return json(400, { error: "Not valid JSON" }); }
  const device = String(b?.device || "");
  if (!/^[a-f0-9]{40,}$/.test(device)) return json(401, { error: "Open the staff app from your own app link." });

  let who;
  try { who = await rpc(process.env, "cash_night_who", { p_device: device }); }
  catch (e) { console.error("cash-night who", e.message); return json(502, { error: e.reason === "nosql" ? "The owner needs to run supabase/021_close_out.sql first." : "Couldn't reach the app right now. Try again in a minute." }); }
  if (!who || !who.ok) {
    if (who && who.reason === "device") return json(401, { error: "This phone was signed out. Ask your manager for a new link." });
    return json(403, { error: "Ask the owner to turn on close out for you." });
  }
  if (b.action === "can") return json(200, { ok: true, name: who.name });

  const tz = process.env.CLOVER_TIMEZONE || process.env.CLOVER_TZ || "America/New_York";
  const today = localDay(0, tz);
  const day = /^\d{4}-\d\d-\d\d$/.test(b?.day || "") ? b.day : today;
  if (day > today || day < addDays(today, -1)) return json(400, { error: "You can only close tonight or last night." });

  // Clover and the server closeouts for the night
  let cl = null, cloverErr = null;
  if (cloverReady(process.env)) { try { cl = await cloverDay(process.env, day); } catch (e) { cloverErr = e.message || "Couldn't reach Clover."; } }
  let outs = [], last = null;
  try {
    outs = (await rpc(process.env, "cash_night_closeouts", { p_account: who.account, p_day: day })) || [];
    last = await rpc(process.env, "cash_night_today", { p_account: who.account, p_day: day });
  } catch (e) { console.error("cash-night data", e.message); }
  const done = new Set(outs.map((o) => o.clover_id).filter(Boolean)), doneN = new Set(outs.map((o) => norm(o.person)));
  const missing = cl ? (cl.employees || []).filter((e) => (e.cashCount || e.cardTips) && !done.has(e.id) && !doneN.has(norm(e.name))).map((e) => e.name) : [];
  const tipsOuts = r2(outs.reduce((s, o) => s + (Number(o.card_tips) || 0), 0));
  const tips = outs.length ? tipsOuts : cl ? cl.cardTips : null;
  const till = Number(who.till) || 0, drawerOk = Number(who.drawerOk) >= 0 ? Number(who.drawerOk) : 5;

  if (b.action === "status") {
    return json(200, {
      ok: true, name: who.name, day, till, drawerOk, tips,
      clover: cl ? { cashSales: cl.cashSales, cashRefunds: cl.cashRefunds, cardTips: cl.cardTips, openTotal: cl.openTotal,
        open: (cl.openOrders || []).slice(0, 10).map((o) => ({ employee: o.employee, title: o.title, total: o.total })) } : null,
      cloverErr: cl ? null : cloverErr || (cloverReady(process.env) ? null : "Clover isn't connected on this site, so type Clover's cash sales yourself."),
      closeouts: outs.map((o) => ({ person: o.person, ok: !!(o.result && o.result.cashOk && o.result.tipsOk), unresolved: !!(o.result && o.result.unresolved) })),
      missing, last,
    });
  }

  if (b.action !== "save") return json(400, { error: "Unknown action" });
  const d = b.data || {};
  const bills = {};
  for (const k of Object.keys(DEN)) { const n = Math.floor(Number((d.bills || {})[k])); if (Number.isFinite(n) && n > 0 && n <= 100000) bills[k] = n; }
  const paidOuts = (Array.isArray(d.paidOuts) ? d.paidOuts : []).slice(0, 20).map((p) => ({ amt: money(p && p.amt), what: String((p && p.what) || "").slice(0, 60), receipt: !!(p && p.receipt) })).filter((p) => p.amt > 0);
  const rolls = money(d.rolls), drops = money(d.drops), tillUsed = d.till == null || d.till === "" ? till : money(d.till);
  const sales = cl ? cl.cashSales : money(d.sales), refunds = cl ? cl.cashRefunds : money(d.refunds);
  const tipsUsed = tips != null ? tips : money(d.tips);
  const counted = r2(Object.entries(bills).reduce((s, [k, n]) => s + DEN[k] * n, 0) + rolls);
  const paid = r2(paidOuts.reduce((s, p) => s + p.amt, 0));
  const expected = r2(sales - refunds - tipsUsed - paid - drops), diff = r2(counted - tillUsed - expected), ok = Math.abs(diff) <= drawerOk + 1e-9;
  const checklist = d.checklist && typeof d.checklist === "object" ? { duties: String(d.checklist.duties || "").slice(0, 40), servers: missing.length ? "Not closed out: " + missing.join(", ").slice(0, 200) : "All closed out", tickets: cl ? (cl.openOrders || []).length + " open" : "" } : null;
  const data = { from: "phone", bills, rolls, till: tillUsed, sales, refunds, tips: tipsUsed, drops, paidOuts, device: null, deviceLabel: null,
    result: { counted, expected, diff, ok }, clover: cl ? { cashSales: cl.cashSales, cashRefunds: cl.cashRefunds, cardTips: cl.cardTips, at: Date.now() } : null, checklist };
  try { await rpc(process.env, "cash_night_save", { p_device: device, p_day: day, p_data: data }); }
  catch (e) { console.error("cash-night save", e.message); return json(502, { error: "Couldn't save the count. Try again in a minute." }); }
  return json(200, { ok: true, result: { counted, net: r2(counted - tillUsed), expected, diff, ok, till: tillUsed, sales, refunds, tips: tipsUsed, paid, drops } });
};
export const config = { path: "/api/cash-night" };
