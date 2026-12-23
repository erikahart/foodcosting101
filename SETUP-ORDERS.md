# Orders from Clover sales: one-time setup

This update makes the app your source of truth for ordering. Every night it pulls yesterday's item
sales from Clover, works out what each recipe used, and recommends each vendor's next order. A manager
reviews the order and taps **Approve & send**. The app emails the rep, copies the sender and the owners,
and checks the order off against the invoice when it's approved.

You do steps 1 to 3 once. Step 4 is for each vendor.

## 1. Upload the files to GitHub (foodcosting101)

Open the repo, click **Add file → Upload files**, and drag in everything from this folder **keeping the folders**:

- `index.html` (replaces the old one)
- `netlify/functions/clover-sync.mjs` (new: the nightly sales pull)
- `netlify/functions/clover-sync-now.mjs` (new: the **Sync now** button)
- `netlify/functions/order-email.mjs` (new: sends orders to reps)
- `netlify/lib/clover.mjs` (new: talks to Clover)
- `supabase/020_clover_orders.sql` (kept in the repo for your records)

Click **Commit changes**. Netlify publishes in about a minute.

## 2. Run the database step in Supabase

1. Open your Supabase project, then **SQL Editor → New query**.
2. Open `supabase/020_clover_orders.sql`, copy all of it, paste it in, and click **Run**.
3. It should say **Success**. It's safe to run again.

## 3. Connect Clover in the app

1. In Clover (on a computer): **Account & Setup → API Tokens → Create new token**. Name it *Kitchen app*.
   Turn on **Orders: Read** and **Inventory: Read**, save, and copy the token.
2. Find your **Merchant ID**: **Account & Setup → Merchants**, or the 13 characters after `/m/` in the
   Clover web address.
3. In the app: **Settings & team → Sales from Clover → Connect Clover**. Paste both and tap
   **Connect and pull sales**. It pulls the last 4 weeks right away, then every night at about 4 AM.
4. On **Ordering**, tap **Match … register items** once if it shows any. Your matches are remembered.

## 4. For each vendor: delivery days and order email

On **Ordering → Recommended orders**, tap **Set delivery days** on each vendor card (or edit the vendor
on **Suppliers**):

- the days you place orders, when delivery arrives, the order-by time, any minimum, and
- **Send orders to**: the rep's email. Vendors without one can still be ordered with **Copy for their
  website** and **Mark as placed**.

## Already set in Netlify (no change needed)

- `POSTMARK_SERVER_TOKEN` and `SUPABASE_SECRET_KEY` are the same ones the morning duty email uses.
- Optional: `ORDER_FROM` to send orders from a different address, for example
  `The Fox Den orders <orders@triplefoxllc.com>` (it must be a sender confirmed in Postmark).
  Without it, orders come from the same address as the duty alerts, and replies go to the manager who sent them.
- Optional: `CLOVER_TZ` if the restaurant isn't on Eastern time (default `America/New_York`).
