// Pulls item sales from Clover, one day at a time, and saves a daily summary for the app.
// Each day is saved as [{ name, qty, amount }] per register item, plus the day's total and order count.
import { rpc } from "./db.mjs";

const TZ = () => process.env.CLOVER_TZ || "America/New_York";
const BASE = () => String(process.env.CLOVER_API_BASE || "https://api.clover.com").replace(/\/$/, "");
export const localDay = (offsetDays = 0, tz = TZ()) => new Date(Date.now() + offsetDays * 864e5).toLocaleDateString("en-CA", { timeZone: tz });
export const addDays = (day, k) => { const d = new Date(day + "T12:00:00Z"); d.setUTCDate(d.getUTCDate() + k); return d.toISOString().slice(0, 10); };
// Milliseconds at local midnight of a YYYY-MM-DD day in the restaurant's time zone.
function midnight(day, tz = TZ()) {
  const [y, m, d] = day.split("-").map(Number), guess = Date.UTC(y, m - 1, d);
  const off = t => { const p = Object.fromEntries(new Intl.DateTimeFormat("en-US", { timeZone: tz, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit" }).formatToParts(new Date(t)).map(x => [x.type, x.value]));
    return Date.UTC(+p.year, +p.month - 1, +p.day, +p.hour, +p.minute, +p.second) - t; };
  let t = guess - off(guess); t = guess - off(t); return t;
}
export class CloverError extends Error { constructor(reason, message) { super(message); this.reason = reason; } }

async function cloverGet(link, path) {
  const res = await fetch(BASE() + path, { headers: { authorization: "Bearer " + link.token, accept: "application/json" } });
  if (res.status === 401 || res.status === 403) throw new CloverError("token", "Clover didn't accept the API token (it may have been deleted or lacks Orders permission).");
  if (res.status === 404) throw new CloverError("merchant", "Clover doesn't know that merchant ID.");
  if (res.status === 429) throw new CloverError("busy", "Clover asked us to slow down. It'll try again next time.");
  if (!res.ok) throw new CloverError("clover", "Clover answered " + res.status + ".");
  return res.json();
}
// One day's item sales.
export async function daySales(link, day) {
  const a = midnight(day), b = midnight(addDays(day, 1)), items = {};
  let total = 0, orders = 0;
  for (let offset = 0; offset < 20000; offset += 1000) {
    const page = await cloverGet(link, `/v3/merchants/${encodeURIComponent(link.merchant_id)}/orders?filter=createdTime>=${a}&filter=createdTime<${b}&expand=lineItems&limit=1000&offset=${offset}`);
    const list = (page && page.elements) || [];
    for (const o of list) {
      const paid = /PAID/i.test(o.paymentState || "") || (!o.paymentState && /locked/i.test(o.state || ""));
      if (!paid) continue;
      orders++;
      for (const li of ((o.lineItems || {}).elements || [])) {
        if (li.refunded || li.exchanged) continue;
        const name = String(li.name || "").trim(); if (!name) continue;
        const qty = li.unitQty ? li.unitQty / 1000 : 1, amount = (Number(li.price) || 0) * qty / 100;
        const k = name.toLowerCase(); (items[k] = items[k] || { name, qty: 0, amount: 0 }); items[k].qty += qty; items[k].amount += amount; total += amount;
      }
    }
    if (list.length < 1000) break;
  }
  const lines = Object.values(items).map(x => ({ name: x.name, qty: Math.round(x.qty * 1000) / 1000, amount: Math.round(x.amount * 100) / 100 })).sort((p, q) => q.qty - p.qty);
  return { lines, total: Math.round(total * 100) / 100, orders };
}
// Brings one kitchen up to yesterday. Re-pulls the last 2 days (late payments and refunds), and does at most `maxDays` per call.
export async function syncLink(env, link, { maxDays = 8, backfill = 28 } = {}) {
  const yesterday = localDay(-1);
  let start = link.last_day ? addDays(String(link.last_day).slice(0, 10), 1) : addDays(yesterday, -(backfill - 1));
  const recheck = addDays(yesterday, -1); if (start > recheck) start = recheck;
  const days = []; for (let d = start; d <= yesterday && days.length < maxDays; d = addDays(d, 1)) days.push(d);
  let saved = 0;
  try {
    for (const day of days) { const s = await daySales(link, day); await rpc(env, "clover_sales_save", { p_account: link.account_id, p_day: day, p_lines: s.lines, p_total: s.total, p_orders: s.orders }); saved++; }
    await rpc(env, "clover_sync_result", { p_account: link.account_id, p_error: null });
  } catch (e) {
    await rpc(env, "clover_sync_result", { p_account: link.account_id, p_error: String(e.message || e).slice(0, 300) }).catch(() => {});
    throw e;
  }
  const more = days.length ? days[days.length - 1] < yesterday : false;
  return { saved, through: days.length ? days[days.length - 1] : link.last_day, more };
}
