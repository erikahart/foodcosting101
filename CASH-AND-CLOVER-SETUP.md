# Cash tab and Clover sync: setup

## What's in this folder

- `index.html`: the food costing app with the new **Cash** tab. It replaces the `index.html` your site has now.
- `netlify/functions/clover-cash.mjs`: a small function that asks Clover for one day's cash totals.

## 1. Add the files

Copy both files into the food costing site's folder, at the same paths. Keep everything that's already in `netlify/functions` (the `/api/data` save function and the invoice reader). Don't replace those files.

If your live `index.html` was changed after October 10, tell Claude before you replace it. This copy is built from the October preview.

## 2. Get a Clover API token

1. Log in to your Clover web dashboard as the owner.
2. Go to **Account & Setup → Business Operations → API Tokens**.
3. Create a token named "Food costing". Give it three read-only permissions:
   - **Payments: Read** (required): cash sales, tips, refunds, change given
   - **Employees: Read**: server names, so tips match by person
   - **Orders: Read**: tickets still open at close
   It needs nothing else.
4. Copy the token. Also copy your **Merchant ID**. It's in the dashboard address bar after `/m/`, and on the Merchants page.

## 3. Add these to Netlify

**Site configuration → Environment variables:**

| Name | Value |
|---|---|
| `CLOVER_API_TOKEN` | the token from step 2 |
| `CLOVER_MERCHANT_ID` | your merchant ID |
| `CLOVER_TIMEZONE` | optional. Defaults to `America/New_York` (Ohio) |
| `CLOVER_PIN` | optional. A PIN managers type to pull from Clover. If it's left out, the function uses `EDIT_PIN` or `KITCHEN_PIN`, if your site has one |

Then redeploy.

## 4. Test it

1. Open the app, go to **Cash**, and tap **Count the drawer**.
2. Tap **Pull cash sales from Clover**. Compare the number with today's Clover sales report.
3. Save one test count. Open the app on another phone and check the count shows up there. Then delete the test count.

## Server closeouts

At the end of a shift, each server opens the Cash tab and taps **Close out my shift**. They enter:
- their name, as it shows in Clover
- the card tips they took
- the cash they're handing in (and their starting bank, if they got one)

The app pulls that server's Clover numbers and works out what they should hand in: the cash tables rung up under their login, minus cash refunds, minus the card tips Clover says they're owed. Then it shows:
- **Balanced**, **Short** or **Over**, and whether their tips match Clover
- the likely reason. For example, a ticket still open for exactly the overage means it was paid in cash but never closed out. Cash tables with no amount handed over typed in are where too much change usually goes out. Extra tips taken explain that much of a shortage.

The **Server report** shows the last 30 days for each server: closeouts, net over/short, times short, times over, and extra tips taken. It flags repeat patterns. **Download closeouts** gives you every closeout as a spreadsheet.

The servers' card tips fill in **Card tips paid in cash** on the drawer count.

Saving needs the app's edit PIN, the same as every other change. So servers need that PIN for now. Note that it also lets them edit menu costs.

Clover links each payment to whoever was logged in when it was taken. If servers close out on each other's logins, the numbers will land on the wrong person.

## The Clover breakdown on a drawer count

Tapping **Pull cash sales from Clover** also shows:
- cash and card tips by server, with each server's entered tips checked against Clover
- cash taken on each Clover device
- tickets still open in Clover (cash taken but never entered shows up here)
- the largest change given, and how many cash payments had no amount handed over typed in
- cash refunds

When the drawer is off, the suggestions use all of this to point at the likely cause.

## What the Clover number includes

For the date on the count, it adds up:

- cash payments
- plus tips added on cash payments
- minus refunds made on that day's cash payments

The total goes in **POS cash sales**. The app also shows that day's card tips, so managers remember to enter any card tips they paid out in cash.

Limits:
- It covers the whole calendar day. If you run more than one drawer or shift a day, managers should type the number for each shift.
- A cash refund on an earlier day's payment isn't counted.
