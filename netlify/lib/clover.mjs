// Clover: one business day's cash, by server and by device. Server only.
// Needs CLOVER_API_TOKEN and CLOVER_MERCHANT_ID. Token permissions (all read-only):
// Payments (required), Employees (server names), Orders (tickets still open).

const usd = (cents) => Math.round(cents || 0) / 100;

function tzOffset(ts, tz) {
  const f = new Intl.DateTimeFormat("en-US", { timeZone: tz, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit" });
  const p = Object.fromEntries(f.formatToParts(new Date(ts)).map((x) => [x.type, x.value]));
  return Date.UTC(+p.year, +p.month - 1, +p.day, +p.hour, +p.minute, +p.second) - ts;
}
function localMidnight(y, m, d, tz) {
  const guess = Date.UTC(y, m - 1, d);
  return guess - tzOffset(guess - tzOffset(guess, tz), tz);
}
export function dayRange(date, tz) {
  const [y, m, d] = date.split("-").map(Number);
  return [localMidnight(y, m, d, tz), localMidnight(y, m, d + 1, tz) - 1];
}
export const cloverReady = (env) => !!(env.CLOVER_API_TOKEN && env.CLOVER_MERCHANT_ID);

export class CloverError extends Error { constructor(status, message) { super(message); this.status = status; } }

export async function cloverDay(env, date) {
  const token = env.CLOVER_API_TOKEN, mid = env.CLOVER_MERCHANT_ID;
  if (!token || !mid) throw new CloverError(501, "Clover isn't connected yet. Add CLOVER_API_TOKEN and CLOVER_MERCHANT_ID in Netlify.");
  const tz = env.CLOVER_TIMEZONE || "America/New_York";
  const [start, end] = dayRange(date, tz);
  const base = (env.CLOVER_API_BASE || "https://api.clover.com").replace(/\/$/, "");
  const headers = { authorization: "Bearer " + token, accept: "application/json" };

  async function list(path, params, timeFiltered) {
    const items = [];
    for (let offset = 0, page = 0; page < 20; page++, offset += 1000) {
      const q = new URLSearchParams(params || []);
      if (timeFiltered) { q.append("filter", "createdTime>=" + start); q.append("filter", "createdTime<=" + end); }
      q.set("limit", "1000"); q.set("offset", String(offset));
      let res;
      try { res = await fetch(`${base}/v3/merchants/${encodeURIComponent(mid)}/${path}?${q}`, { headers }); }
      catch { return { ok: false, status: 0, items }; }
      if (!res.ok) return { ok: false, status: res.status, items };
      const els = (await res.json()).elements || [];
      items.push(...els);
      if (els.length < 1000) break;
    }
    return { ok: true, status: 200, items };
  }

  const [pay, emp, ord] = await Promise.all([
    list("payments", [["expand", "tender"], ["expand", "refunds"]], true),
    list("employees", [], false),
    list("orders", [["expand", "payments"]], true),
  ]);
  if (!pay.ok) {
    if (pay.status === 401 || pay.status === 403) throw new CloverError(502, "Clover refused the API token. Check that it's still active and has Payments read permission.");
    throw new CloverError(502, pay.status ? "Clover answered with error " + pay.status + ". Try again in a minute." : "Couldn't reach Clover. Try again in a minute.");
  }

  const notes = [];
  const names = new Map(emp.items.map((e) => [e.id, e.name || e.nickname || ""]));
  if (!emp.ok) notes.push("Server names need the Employees read permission on the Clover token.");
  if (!ord.ok) notes.push("Open tickets need the Orders read permission on the Clover token.");
  const nameOf = (id) => (id && names.get(id)) || (id ? "Employee " + id.slice(-4) : "Unknown");
  const isCash = (p) => { const t = p.tender || {}; return t.labelKey === "com.clover.tender.cash" || /^cash$/i.test(t.label || ""); };

  const byEmp = new Map(), byDev = new Map();
  const empRow = (id) => {
    const k = id || "none";
    if (!byEmp.has(k)) byEmp.set(k, { id: id || null, name: nameOf(id), cashSales: 0, cashTips: 0, cardTips: 0, refunds: 0, cashCount: 0, noTendered: 0, noTenderedTotal: 0, changes: [], openOrders: [] });
    return byEmp.get(k);
  };
  let cashSales = 0, cashTips = 0, cashRefunds = 0, cardTips = 0, count = 0, noTendered = 0, noTenderedTotal = 0;
  const changes = [], refunds = [];

  for (const p of pay.items) {
    if (p.result && p.result !== "SUCCESS") continue;
    const eid = p.employee && p.employee.id, e = empRow(eid), tip = p.tipAmount || 0;
    if (!isCash(p)) { cardTips += tip; e.cardTips += tip; continue; }
    const amt = p.amount || 0;
    const ref = ((p.refunds && p.refunds.elements) || []).reduce((s, r) => s + (r.amount || 0), 0);
    count++; cashSales += amt; cashTips += tip; cashRefunds += ref;
    e.cashSales += amt; e.cashTips += tip; e.refunds += ref; e.cashCount++;
    const did = (p.device && p.device.id) || "none";
    if (!byDev.has(did)) byDev.set(did, { id: did, label: did === "none" ? "Unknown device" : "Device ending " + did.replace(/-/g, "").slice(-4).toUpperCase(), cashIn: 0, cashSales: 0, cashTips: 0, refunds: 0, cashCount: 0 });
    const d = byDev.get(did); d.cashIn += amt + tip - ref; d.cashSales += amt; d.cashTips += tip; d.refunds += ref; d.cashCount++;
    if (p.cashTendered && p.cashTendered > amt + tip) {
      const ch = { time: p.createdTime, employee: nameOf(eid), amount: usd(amt + tip), tendered: usd(p.cashTendered), change: usd(p.cashTendered - amt - tip) };
      changes.push(ch); e.changes.push(ch);
    } else if (!p.cashTendered) { noTendered++; noTenderedTotal += amt + tip; e.noTendered++; e.noTenderedTotal += amt + tip; }
    if (ref) refunds.push({ time: p.createdTime, employee: nameOf(eid), amount: usd(ref) });
  }

  const openOrders = ord.items
    // Open = money still owed: the ticket's total minus what's been paid on it. Paid, refunded,
    // credited and deleted tickets don't count, nor do $0 tickets.
    .filter((o) => {
      if ((o.total || 0) <= 0 || o.state === "deleted" || o.deleted) return false;
      if (["PAID", "REFUNDED", "CREDITED", "PARTIALLY_REFUNDED"].includes(o.paymentState)) return false;
      const paid = ((o.payments && o.payments.elements) || []).filter((p) => !p.result || p.result === "SUCCESS").reduce((s, p) => s + (p.amount || 0), 0);
      o._owed = o.total - paid;
      return o._owed > 1;
    })
    .map((o) => ({ time: o.createdTime, employeeId: (o.employee && o.employee.id) || null, employee: nameOf(o.employee && o.employee.id), total: usd(o._owed), title: o.title || "" }))
    .sort((a, b) => b.total - a.total);
  for (const o of openOrders) empRow(o.employeeId).openOrders.push(o);

  const employees = [...byEmp.values()]
    .filter((e) => e.cashCount || e.cardTips || e.openOrders.length)
    .map((e) => ({ ...e, cashSales: usd(e.cashSales), cashTips: usd(e.cashTips), cardTips: usd(e.cardTips), refunds: usd(e.refunds), noTenderedTotal: usd(e.noTenderedTotal),
      changes: e.changes.sort((a, b) => b.change - a.change).slice(0, 3), openOrders: e.openOrders.slice(0, 10) }))
    .sort((a, b) => a.name.localeCompare(b.name));

  return {
    date, count, cashSales: usd(cashSales), cashTips: usd(cashTips), cashRefunds: usd(cashRefunds),
    cashIn: usd(cashSales + cashTips - cashRefunds), cardTips: usd(cardTips),
    employees,
    staff: emp.items.filter((e) => !e.deletedTime).map((e) => ({ id: e.id, name: e.name || e.nickname || "" })).filter((e) => e.name),
    devices: [...byDev.values()].map((d) => ({ ...d, cashIn: usd(d.cashIn), cashSales: usd(d.cashSales), cashTips: usd(d.cashTips), refunds: usd(d.refunds) })).sort((a, b) => b.cashIn - a.cashIn),
    bigChange: changes.sort((a, b) => b.change - a.change).slice(0, 8),
    noTendered, noTenderedTotal: usd(noTenderedTotal),
    openOrders: openOrders.slice(0, 15), openTotal: usd(openOrders.reduce((s, o) => s + o.total * 100, 0)),
    refunds, notes,
  };
}

// Match a schedule name to a Clover employee: saved match, exact name, then a unique first name.
const norm = (s) => String(s || "").toLowerCase().replace(/[^a-z0-9 ]+/g, " ").replace(/\s+/g, " ").trim();
export function matchEmployee(day, person, savedId) {
  const pool = (day.staff || []).length ? day.staff : day.employees;
  if (savedId && pool.some((e) => e.id === savedId)) return savedId;
  const n = norm(person), first = n.split(" ")[0];
  const exact = pool.find((e) => norm(e.name) === n);
  if (exact) return exact.id;
  const firsts = pool.filter((e) => norm(e.name).split(" ")[0] === first);
  if (first && firsts.length === 1) return firsts[0].id;
  return null;
}
export function employeeRow(day, cloverId, fallbackName) {
  return day.employees.find((e) => e.id === cloverId) ||
    { id: cloverId, name: ((day.staff || []).find((s) => s.id === cloverId) || {}).name || fallbackName, cashSales: 0, cashTips: 0, cardTips: 0, refunds: 0, cashCount: 0, noTendered: 0, noTenderedTotal: 0, changes: [], openOrders: [] };
}

// Server closeout math. Servers keep their cash tables' cash, take their card tips out of it,
// and hand in the rest. What they should hand in: cash tables - cash refunds - card tips owed.
// (Cash tips rung into Clover on cash tables are theirs to keep.)
export function closeoutMath(e, { cardTips, handIn, bank, ok }) {
  const r2 = (v) => Math.round(v * 100) / 100;
  const handed = r2((handIn || 0) - (bank || 0));
  const expected = r2(e.cashSales - e.refunds - e.cardTips);
  const tipsGap = r2((cardTips || 0) - e.cardTips);          // > 0 took too much, < 0 owed more
  const other = r2(handed - expected + tipsGap);              // over/short once tips are made right
  const tipsOk = Math.abs(tipsGap) < 0.01, cashOk = Math.abs(other) <= (ok ?? 2);
  return { handed, expected, tipsGap, other, tipsOk, cashOk, status: tipsOk && cashOk ? "good" : other < -(ok ?? 2) ? "bad" : "warn" };
}
