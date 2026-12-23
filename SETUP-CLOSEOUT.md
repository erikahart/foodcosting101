# Close out + owner-only money (Dec 23, 2026)

1. Supabase: SQL Editor > New query > paste supabase/021_close_out.sql > Run. (Once. Safe to run again.)
2. GitHub (foodcosting101): Add file > Upload files > drag in index.html and the netlify and supabase folders > Commit changes.
3. In the app (as the owner): Settings & team > Team > tick "Can do close out" next to each closer.
4. Close out > History > Settings: type the starting cash (the bank) you leave in the drawer.

Who sees what
- Owner: Owner view, Profit coach, Close out history, monthly bills. The server refuses these to everyone else.
- Anyone the owner ticks: the Close out screen only. They can fix their own close out for 3 days, can't see history.
- Managers keep ordering, invoices, menu costs and the schedule.

The Owner view's bills and payroll move out of the shared kitchen data into an owners-only store the first time the owner opens the app after step 1.
