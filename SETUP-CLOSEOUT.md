# Close out for chosen people + owner-only money (Dec 23, 2026)

1. Supabase: SQL Editor > New query > paste supabase/021_close_out.sql > Run. Safe to run again.
2. In the app (as an owner): Settings & team > Team > tick "Can do close out" next to each person who closes.

Who sees what
- Owners: Owner view, Profit coach, the Close out (Cash) page with 45 days of history, the server report,
  cash settings and deleting counts. Monthly bills and payroll are kept in an owners-only store.
- People with "Can do close out" (any role): the Close out (Cash) page for today and the last 2 days:
  server closeouts, counting the drawer, Clover check. No server report, no settings, no deleting.
- Managers: ordering, invoices, menu costs, schedule. They need the tick for close out like anyone else.
- Servers still close themselves out in the staff app, as before.

## Close the night on the staff phone app (Dec 23)
- Settings & team > Staff: pick "Staff + close out" (or "Manager + close out") next to a phone-app person.
- On their phone (opened from their own app link), Home shows "Close the night":
  1. Closing checklist: today's Closing duty lists (Schedule > Duties, set to Closing). Tap each when done.
  2. Servers closed out: who has, and who's on Clover but hasn't.
  3. Tickets closed in Clover: any still open.
  4. Count the drawer: bills and coins, till, safe drop, paid-outs. Clover's cash sales and tips fill in by themselves.
- The count shows on the Close out page in the main app (counted by their name). One phone count per night; a recount replaces it.
- Everyone else still has the regular Close out (their own tips and cash).
- New file: netlify/functions/cash-night.mjs. Run the updated supabase/021_close_out.sql again (safe to re-run).
