// Server closeout from the staff app (no login, the tablet link code instead).
// POST /api/cash-closeout { token, action: "check" | "save", day, person, personId, cloverId,
//   cardTips, cardTipsEntered, handIn, bank, unresolved }
// "check" compares with Clover and saves nothing. "save" checks again and saves.
// Netlify env vars: CLOVER_API_TOKEN, CLOVER_MERCHANT_ID, SUPABASE_URL, SUPABASE_SECRET_KEY.
import { rpc } from "../lib/db.mjs";
import { cloverDay, cloverReady, CloverError, matchEmployee, employeeRow, closeoutMath } from "../lib/clover.mjs";
const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
const money = (v) => { const x = Number(v); return Number.isFinite(x) && x >= 0 && x <= 100000 ? Math.round(x * 100) / 100 : null; };
const SERVER_OK = () => { const v = Number(process.env.CASH_SERVER_OK); return Number.isFinite(v) && v >= 0 ? v : 2; };

export default async (req) => {
  if (req.method !== "POST") return json(405, { error: "Method not allowed" });
  let b; try { b = await req.json(); } catch { return json(400, { error: "Not valid JSON" }); }
  const token = String(b?.token || "");
  if (token.length < 40 || !/^[A-Za-z0-9]+$/.test(token)) return json(401, { error: "This staff app link isn't valid." });
  const day = /^\d{4}-\d\d-\d\d$/.test(b?.day || "") ? b.day : null, person = String(b?.person || "").trim().slice(0, 40);
  const cardTips = money(b?.cardTips), handIn = money(b?.handIn), bank = money(b?.bank ?? 0) ?? 0;
  if (!day || !person || cardTips == null || handIn == null) return json(400, { error: "Fill in your tips and the cash you're handing in." });

  let acct;
  try { acct = await rpc(process.env, "cash_token_account", { p_token: token }); }
  catch (e) { console.error("closeout token", e.message); return json(502, { error: e.reason === "nosql" ? "A manager needs to run supabase/013_cash.sql first." : "Couldn't reach the app right now. Try again in a minute." }); }
  if (!acct) return json(401, { error: "This staff app link isn't active anymore." });

  // Clover check
  let emp = null, math = null, clover = cloverReady(process.env);
  if (clover) {
    let dayData;
    try { dayData = await cloverDay(process.env, day); }
    catch (e) { return json(e instanceof CloverError ? e.status : 502, { error: e instanceof CloverError ? e.message : "Couldn't reach Clover. Try again in a minute." }); }
    let cloverId = b?.cloverId && (dayData.staff || []).some((s) => s.id === b.cloverId) ? b.cloverId : null;
    if (!cloverId) {
      let saved = [];
      try { saved = (await rpc(process.env, "cash_clover_ids", { p_account: acct })) || []; } catch {}
      const prev = saved.find((s) => (b.personId && s.person_id === b.personId) || s.person.toLowerCase() === person.toLowerCase());
      cloverId = matchEmployee(dayData, person, prev && prev.clover_id);
    }
    if (!cloverId) {
      const active = new Set(dayData.employees.map((e) => e.id));
      const staff = (dayData.staff || []).slice().sort((a, b2) => (active.has(b2.id) - active.has(a.id)) || a.name.localeCompare(b2.name));
      return json(200, { ok: false, reason: "pick", staff: staff.slice(0, 60) });
    }
    emp = employeeRow(dayData, cloverId, person);
    math = closeoutMath(emp, { cardTips, handIn, bank, ok: SERVER_OK() });
  }
  if (b.action !== "save") return json(200, { ok: true, clover, emp, math, ok_range: SERVER_OK() });

  const entered = money(b?.cardTipsEntered);
  const result = math ? { ...math, tipsEntered: entered ?? cardTips, unresolved: !!b.unresolved && !math.tipsOk } : null;
  let saved;
  try {
    saved = await rpc(process.env, "cash_closeout_save", { p_token: token, p_day: day, p_person: person, p_person_id: String(b?.personId || "") || null, p_clover_id: emp ? emp.id : null,
      p_card_tips: cardTips, p_hand_in: handIn, p_bank: bank, p_clover: emp, p_result: result });
  } catch (e) { console.error("closeout save", e.message); return json(502, { error: e.reason === "nosql" ? "A manager needs to run supabase/013_cash.sql first." : "Couldn't save right now. Try again in a minute." }); }
  if (!saved || !saved.ok) return json(400, { error: saved && saved.reason === "cap" ? "Too many closeouts today. Ask a manager." : "Something in the closeout wasn't right." });
  return json(200, { ok: true, saved: true, clover, emp, math, ok_range: SERVER_OK() });
};
export const config = { path: "/api/cash-closeout" };
