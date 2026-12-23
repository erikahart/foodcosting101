// Every night: pull yesterday's item sales from Clover for each kitchen that connected it.
import { rpc } from "../lib/db.mjs";
import { syncLink } from "../lib/clover.mjs";
export default async () => {
  let links = [];
  try { links = await rpc(process.env, "clover_links_due", {}) || []; } catch (e) { console.error("clover sync: couldn't read kitchens", e.message); return; }
  for (const link of links) {
    try { const r = await syncLink(process.env, link, { maxDays: 6 }); console.log("clover sync:", link.account_id, "saved", r.saved, "through", r.through); }
    catch (e) { console.error("clover sync:", link.account_id, e.message); }
  }
};
export const config = { schedule: "15 9 * * *" };   // about 4 AM in Ohio, after the night's sales close
