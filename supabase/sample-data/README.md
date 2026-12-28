# Sample data for testing (development only)

Made-up restaurants, people and orders, so every screen has something to try.
Only for **hello-zen-dev**, never for production.

| File | What it does |
| --- | --- |
| `load.sql` | Builds the sample. Run it again any time to start fresh. |
| `check.sql` | Checks that the numbers fit together. Changes nothing. |
| `remove.sql` | Removes the sample and its people. |

Your own login and any other group are never touched. `load.sql` and
`remove.sql` are all or nothing: if something fails, nothing changes. Loading
again removes everything you changed **inside the three sample groups** and
makes new table QR codes, so print those again.

## Load it (Windows)

The database needs all migrations first (`npx supabase db push --remote`).

1. In the project folder, copy the file to the clipboard:

       Get-Content supabase\sample-data\load.sql -Raw -Encoding UTF8 | Set-Clipboard

2. Open Supabase, choose the project **hello-zen-dev**, then **SQL Editor** and a new query.
3. Paste (Ctrl+V) and press **Run**. Supabase warns that the query deletes
   things: that is the old sample. If it also asks about row level security,
   choose to run **without** it: those tables are only temporary.
4. After up to a minute you get a list of people. **Write down the password**;
   it is the same for all of them, new each time, and shown only once.

## Who can sign in

All emails end in `@zen.test` (they do not exist, so no email arrives anywhere).

| Sign in as | Role | Place |
| --- | --- | --- |
| `owner`, `admin`, `group`, `reviews` | Owner, Administrator, Group Manager, Authorized Person | Qamar Restaurants |
| `brand.bayt`, `supervisor` | Brand Manager, Brand Supervisor | Bayt Qamar (restaurant) |
| `brand.coffee` | Brand Manager | Qamar Coffee (café with a counter) |
| `manager.` + `abdoun`, `irbid`, `rainbow`, `khalda` | Branch Manager | that branch |
| `cashier.` + `abdoun`, `irbid`, `rainbow`, `khalda` | Cashier | that branch |
| `waiter.abdoun` (also works in Irbid), `waiter.irbid` | Waiter | that branch |
| `kitchen.` + `abdoun`, `irbid`, `rainbow` | Kitchen Staff | that branch |
| `owner.sahel`, `cashier.sahel` | Owner, Cashier | Sahel Grill, a separate small customer |
| `owner.zaman` | Owner | Zaman Kitchen, a **suspended** customer: look, but change nothing |

## What is waiting for you

- **Abdoun, tables:** A1 has a dish ready to serve. A2 has new phone guests to
  check. A3 has two phones ordering separately. A4 has an open bill with a
  discount. A5 is partly paid. A6 wants to pay by card. T4 is out of use.
- **Rainbow Street, counter:** one order waits for payment, one is new, one is
  being made, one is ready to collect.
- **Prices:** one request waits for `brand.bayt`, one big change waits for `owner`.
- **Reviews:** 5 weeks of ratings; the newest low ones may still need someone.
- **Reports and History:** about 900 bills over 5 weeks, with refunds,
  discounts, cash differences and a few unpaid bills.
- **Practice mode:** tax invoices (Bayt Qamar) and online payment are on, and
  nothing real is sent or charged.
- **Khalda** has paused QR ordering, and **Irbid** has normal opening hours. The
  other branches are open day and night, so you can test at any time.

The busy tables belong to the day you load the sample. Load it again on the day
you want to test.
