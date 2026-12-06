# Cash: server closeouts and drawer counts, checked against Clover

## What it does

**Servers (staff app):** at the end of a shift, a server taps **Close out** on the staff app home screen. They enter:
- the card tips they took
- the cash they're handing in
- their starting bank, if they got one

The app checks those numbers against Clover:

1. **Tips have to match Clover.** If they took too much, the app tells them "Put $X back." If they took too little, it tells them "Take $X more." They tap "Done" once they've fixed it. They can't finish until the tips match, unless they choose "Save it for a manager to check."
2. **The cash is then checked.** What they should hand in = the cash tables rung under their Clover login − cash refunds − their card tips. The result shows as **Balanced** (within $2), **Short** or **Over**. When it's off, the app lists the most likely reason: a ticket still open for exactly that amount, cash tables where change was worked out by hand, the biggest change they gave, a refund, a discount given at the table, and so on.

**Managers (main app → Cash):**
- Today's server closeouts, and anyone on Clover who hasn't closed out yet
- **Count the drawer:** counted cash − the $200 till should equal Clover's cash sales − refunds − card tips paid out − paid-outs − cash dropped in the safe. If it doesn't, the app suggests where to look:
  - which server was off
  - tips not settled
  - who hasn't closed out
  - open tickets
  - change worked out by hand
  - cash taken on more than one device
  - round amounts, which point to a bill rather than coins
  - missing paid-outs
- A Clover breakdown for the day: by server, by device, open tickets, biggest change given, refunds
- **Server report** for the last 30 days: net over/short, times short and over, extra tips taken, and patterns to look at. **Download** gives you a spreadsheet.
- Settings: the till amount (default $200) and how close the drawer has to be to count as balanced (default $5).

## Setup (about 15 minutes)

### 1. Database
Supabase → **SQL Editor** → **New query**. Paste all of `supabase/013_cash.sql` and click **Run**. It's safe to run again.

### 2. Clover API token
1. Log in to your Clover web dashboard as the owner.
2. Go to **Account & Setup → Business Operations → API Tokens → Create new token**.
3. Name it "Fox Den app". Turn on **read** for **Payments**, **Employees** and **Orders**. Nothing else.
4. Copy the token. Also copy your **Merchant ID**, which is in the dashboard address after `/m/`.

### 3. Netlify environment variables
Go to **Site configuration → Environment variables** and add:

| Name | Value |
|---|---|
| `CLOVER_API_TOKEN` | the token from step 2 |
| `CLOVER_MERCHANT_ID` | your merchant ID |
| `CLOVER_TIMEZONE` | optional. Defaults to `America/New_York` |
| `CASH_SERVER_OK` | optional. How many dollars a server can be off and still count as balanced. Default 2 |

The app already uses `SUPABASE_URL`, `SUPABASE_ANON_KEY` and `SUPABASE_SECRET_KEY`. These features need them too.

### 4. Deploy
Deploy the way you always do, from GitHub or by drag-and-drop. The function files only run on a deploy that includes the `netlify` folder.

## Matching names
The first time a server closes out, the app matches their schedule name to their Clover login: first by full name, then by first name if only one person has it. If it can't tell, the server taps their name in a list, and the app remembers it from then on.

Clover links each payment to whoever was logged in when it was taken. If servers ring tables on each other's logins, the numbers land on the wrong person.

## Files in this update
- **New:** `netlify/lib/clover.mjs`, `netlify/functions/clover-cash.mjs`, `netlify/functions/cash-closeout.mjs`, `supabase/013_cash.sql`, `CASH-SETUP.md`
- **Changed:** `index.html` (a Cash page in the menu), `tablet.html` (a Close out tile and screen)
- Nothing else changed.
