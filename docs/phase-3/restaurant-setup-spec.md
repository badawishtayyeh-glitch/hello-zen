# Hello-Zen Phase 3: Restaurant setup specification

Draft for the Product Owner's approval, Dec 23, 2026. The living copy is the shared document; this file is a snapshot.

## Purpose and status

This phase tells the system how each branch works: its tables and QR codes, its kitchen stations, when it is open, and which service charge and sales tax it adds. Ordering (Phase 4) and bills (Phase 5) both need these answers first.

**Status: draft, waiting for the Product Owner’s approval.** Nothing has been built. After approval, each building step is a separate pull request that you review before it touches Supabase.

**Phase number.** The original roadmap had Restaurant Configuration as Phase 2 and Menu and Pricing as Phase 3. We built menus first, so this is Phase 3. Ordering stays Phase 4.

## Glossary

| Term | What it means in simple words |
| --- | --- |
| Area | A part of the branch where guests sit, such as Terrace, Family Section or First Floor. |
| Table | One table guests can sit at, with a name or number such as “12” or “T4”. |
| Table QR code | The printed square a guest scans with a phone. It opens the menu for that exact table. |
| Kitchen station | A place where food or drinks are prepared, such as Grill, Cold Kitchen or Bar. |
| Routing | The rules that decide which station receives which dish. |
| Opening hours | The normal weekly times when a branch serves guests. |
| Special days | Dates with different hours, such as Ramadan, Eid or a private event. |
| Pause | A switch that stops new QR orders for a while, for example when the kitchen is overloaded. |
| Service charge | A percentage the restaurant adds to the subtotal. |
| Sales tax | The government tax added to the subtotal plus the service charge. The handover calls it VAT. |
| Rate preset | A ready-made service and tax rate for a place, prepared by Hello-Zen, that a restaurant can pick. |

## Tables, areas and QR codes

Every table belongs to one branch and gets its own permanent QR code.

**Areas and tables**

- An area has a name in Arabic and English and a display order. A small restaurant can use just one area.
- A table has a short name or number, an area, and a number of seats. Two active tables in one branch cannot share a name.
- A manager can add many tables at once, for example “tables 1 to 20, 4 seats, Terrace”.
- A table can be switched **out of use**, for example when it is broken, and back again. Its QR code then shows “please ask our staff”.
- A table is archived, never deleted, so old orders will still show where they were served.

**QR codes**

- The code contains a web address with a long random code. It never contains the table number or branch, so nobody can guess another table’s address.
- Renaming a table, or moving it to another area, keeps the same QR code. Nothing needs reprinting.
- A manager can press **Replace QR code** if a card is lost or its photo is shared online. The old code stops working at once and a new card is printed.
- Managers can print one card, one area or the whole branch. Each card shows the brand name, the table name, and “Scan to see the menu” in Arabic and English.

**Before printing real cards:** the QR code holds our web address, so the final Hello-Zen domain must be chosen first. Codes printed during development are for testing only.

The page a guest sees after scanning, and the temporary guest session, come with ordering in Phase 4. Until then a scanned code opens a simple “ordering is not available yet” page that reveals nothing about the restaurant.

Someone could keep a photo of a QR code and order from home. Phase 4 will decide the protection, for example a waiter confirming the first order at each table.

## Kitchen stations and routing

Each branch lists its own stations, because two branches of one brand can have different kitchens. Every dish goes to exactly one station.

The system picks the station in this order:

1. If the dish has its own rule at this branch, use that station.
2. Otherwise, if its category has a rule at this branch, use that station.
3. Otherwise, use the branch’s **main station**.

The third step means a new dish always reaches the kitchen, even if nobody set a rule for it.

| Example rule at one branch | Goes to |
| --- | --- |
| Category: Burgers | Grill |
| Category: Hot Drinks | Bar |
| Dish: Ice Cream Burger (exception) | Desserts |
| Everything else | Main Kitchen (main station) |

- A station has a name in Arabic and English and a display order.
- Every branch starts with one main station called Main Kitchen. A small restaurant can stop there.
- A station cannot be archived while rules point to it, and the main station cannot be archived until another one takes its place.
- Extras and options, such as “no onions”, go with their dish.
- **Copy setup** copies stations and rules from another branch of the same brand, to save typing.

The kitchen screens, sound alerts and printed tickets come in Phase 4 and will use these stations.

## Opening hours and the QR ordering switch

A guest can order by QR only when the branch is open, QR ordering is on, and the table is in use.

**Opening hours**

- Each day of the week has one or more periods, for example 12:00 to 16:00 and 18:00 to 01:00. A day with no periods is closed.
- A period can pass midnight. “18:00 to 01:00” on Thursday ends at 1:00 on Friday morning.
- Times use the branch’s own time zone from Phase 1.
- **Last order** is a number of minutes before closing when QR ordering stops. It starts at 30 minutes and can be changed, or set to 0.
- Copying hours from one day to others, or from another branch, takes one step.

**Special days**

- A special day covers one date or a range, has a name such as “Ramadan” or “Eid”, and is either closed or has its own hours.
- Special days replace the normal hours on those dates, then the normal hours return by themselves.
- Two special days of one branch cannot cover the same date.

Phase 2 menus already have their own times, such as Breakfast until 11:30. Both rules apply: a menu shows only when it is active **and** the branch is open.

**The QR ordering switch**

- QR ordering is **off** for a new branch until a manager turns it on, so nothing opens by accident.
- A Branch Manager can pause it and choose 15, 30 or 60 minutes, or “until I resume”. A short reason is optional.
- A timed pause ends by itself. Nobody has to remember it.
- While paused, guests still see the menu, with a message to ask the staff. Waiters and cashiers can always take orders.
- Every pause and resume is written to the audit log with the person, time and reason.

## Service charge and sales tax

Each branch has its own service charge and tax rates, and every change has a start date, so old bills never change.

**The approved Jordan calculation**, with example rates of 10% and 16%:

| Step | Calculation | Amount (JOD) |
| --- | --- | --- |
| Subtotal | Menu prices | 10.000 |
| Service charge | 10.000 × 10% | 1.000 |
| Sales tax | (10.000 + 1.000) × 16% | 1.760 |
| **Total** |  | **12.760** |

**Rules**

- A rate change is a new line with a start date, today or later. A line that has already started can never be edited or deleted.
- A future change can be cancelled before it starts.
- When bills arrive in Phase 5, each bill keeps its own copy of the rates and the calculation rule.
- Each branch has one service charge rate. It applies to table service and to counter pickup (the Pager) alike.
- Every dish at a branch uses the same tax rate in this phase.
- A branch with no rates is marked **not ready**. Phase 4 will not let it take orders, so nobody is charged the wrong amount by default.
- The screen shows the example above with the branch’s own rates before saving, so mistakes are easy to see.

**Rate presets.** Hello-Zen keeps a list of common rates by country and city. A restaurant picks one or types its own. Changing a preset later never changes a branch by itself; the restaurant decides.

**What we found about Jordan’s rates**

- The general sales tax rate is 16% ([PwC, reviewed July 2026](https://taxsummaries.pwc.com/jordan/corporate/other-taxes)).
- From July 1, 2020, hotels and tourist-classified restaurants moved to 8% sales tax and a 5% service charge, down from 16% and 10% ([Al-Mamlaka](https://almamlakatv.com/news/42081-%D8%AA%D8%AE%D9%81%D9%8A%D8%B6-%D8%B6%D8%B1%D9%8A%D8%A8%D8%A9-%D8%A7%D9%84%D9%85%D8%A8%D9%8A%D8%B9%D8%A7%D8%AA-%D8%B3%D9%8A%D9%82%D9%84%D9%84-%D8%A3%D8%B3%D8%B9%D8%A7%D8%B1-%D8%A7%D9%84%D8%AE%D8%AF%D9%85%D8%A7%D8%AA-%D8%A7%D9%84%D9%81%D9%86%D8%AF%D9%82%D9%8A%D8%A9-%D9%88%D8%A7%D9%84%D9%85%D8%B7%D8%A7%D8%B9%D9%85-%D8%A7%D9%84%D8%B3%D9%8A%D8%A7%D8%AD%D9%8A%D8%A9-13)).
- We could not confirm whether those reduced rates still apply today, or the current restaurant rate in Aqaba.

**To check with an accountant before the pilot:** the current rates for tourist-classified, other and Aqaba restaurants. No preset is offered to real customers until this is confirmed.

## Who can do what

This phase adds six permissions to the existing roles. No new roles are needed.

| New permission | What it allows |
| --- | --- |
| `setup.view` | See tables, stations, hours and rates within your scope |
| `tables.manage` | Create and edit areas and tables, print and replace QR codes |
| `stations.manage` | Create and edit kitchen stations and routing rules |
| `hours.manage` | Edit opening hours, special days and last order time |
| `qr_ordering.manage` | Turn QR ordering on, pause and resume it |
| `charges.manage` | Set service charge and tax rates |

| Role | View | Tables, stations, hours | QR ordering switch | Service charge and tax |
| --- | --- | --- | --- | --- |
| Customer Owner | All branches | Yes | Yes | Yes |
| Customer Administrator | All branches | Yes | Yes | Yes |
| Customer Group Manager | All branches | No | No | No |
| Customer Authorized Person | All branches | No | No | No |
| Brand Manager | Own brand | Own brand | Own brand | No |
| Brand Supervisor | Own brand | No | No | No |
| Branch Manager | Own branch | Own branch | Own branch | No |
| Cashier, Waiter, Kitchen Staff | Own branch | No | No | No |
| Platform Support Admin | Only in support window | No | No | No |

Platform Super Admins manage the rate presets. As before, a suspended customer is read-only.

## Audit and security

This phase follows every rule from Phases 1 and 2. These points are new:

- The audit log records every change to areas, tables, stations, routing, hours, special days and rates. It also records each QR code replacement, pause and resume.
- The audit log never stores the secret part of a QR code.
- Cashiers, waiters and kitchen staff can see tables but cannot read the QR codes themselves.
- All new tables have Row Level Security on, with rules written and tested in the same pull request.
- Replacing a QR code, pausing, and changing rates run as server-side database functions, so their checks cannot be skipped from the browser.

## Proposed database tables

This phase needs 10 new tables.

| Table | One row is… | Key links and fields |
| --- | --- | --- |
| `dining_areas` | One area of a branch | → branch; names AR/EN, display order |
| `dining_tables` | One table guests sit at | → branch, → area; name, seats, in use yes/no |
| `table_qr_codes` | One QR code, current or replaced | → table; random code, created by, replaced when and by |
| `kitchen_stations` | One station of a branch | → branch; names AR/EN, main station yes/no, display order |
| `station_routes` | One routing rule | → branch, → station, → category or product |
| `special_days` | One date or range with different hours | → branch; names AR/EN, first and last date, closed yes/no |
| `opening_hours` | One open period | → branch, → special day (empty for normal weeks); weekday, opens, closes |
| `branch_ordering_settings` | The ordering settings of one branch | → branch; QR ordering on/off, paused until, reason, last order minutes |
| `branch_charge_rates` | One set of rates from a start date | → branch; service %, tax %, calculation rule, start date, cancelled when |
| `charge_rate_presets` | One ready-made rate | country, city, names AR/EN, service %, tax %, source, confirmed on |

Every customer table also gets the standard columns: `id`, `customer_id`, `created_at`, `updated_at`, `created_by`, and `archived_at` where records can be archived. `charge_rate_presets` belongs to Hello-Zen, not to a customer.

Two choices prepare for later phases. Tables have seats and areas, which future reservations need. Tables and orders stay separate, so one table can have several independent orders.

## Scope

| In this phase | Later |
| --- | --- |
| Areas, tables, printable QR codes | Guest menu page, guest sessions and ordering (Phase 4) |
| Stations and routing rules | Kitchen screens, sound alerts, printed tickets (Phase 4) |
| Opening hours, special days, last order time | Reservations and a drawn floor plan |
| QR ordering on, pause and resume | Pager counters and their QR codes (Phase 4) |
| Service charge and tax rates with start dates | Bills, rounding, discounts and tax invoices (Phase 5) |
| Screens for all of this in Arabic and English | Different tax rates for different dishes |

## Building steps

1. Areas, tables and QR codes (database).
2. Kitchen stations and routing (database).
3. Opening hours, special days and the QR ordering switch (database).
4. Service charge and tax rates (database).
5. The screens for all four, in Arabic and English.

## Acceptance tests

- [ ] A user of Customer A sees none of Customer B’s tables, QR codes, stations, hours or rates.
- [ ] Two active tables in one branch cannot have the same name; two branches can both have a table 1.
- [ ] Renaming a table keeps its QR code. Replacing the code makes the old one stop working at once.
- [ ] A Waiter can see tables but cannot edit them or read their QR codes.
- [ ] A dish with its own rule goes to that station, a dish without one follows its category, and any other dish goes to the main station.
- [ ] A period from 18:00 to 01:00 counts as open at 00:30 the next day.
- [ ] A special day replaces the normal hours, and the normal hours return after it.
- [ ] A 30-minute pause ends by itself, and the audit log shows who paused and why.
- [ ] A Branch Manager can pause their own branch but not another branch.
- [ ] A Branch Manager cannot change service charge or tax rates.
- [ ] A rate that starts next month does not change today’s rate, and a started rate cannot be edited.
- [ ] With 10% and 16%, a 10.000 subtotal gives exactly 12.760.
- [ ] All screens work in Arabic (right-to-left) and English.

## For experienced developer review

| Decision to review | Why it matters |
| --- | --- |
| Random QR codes and how they are looked up | Guests are not signed in, so this is the first door open to the public. |
| Open or closed worked out from hours, special days, pauses and time zone | Hours past midnight are easy to get wrong. |
| Rates kept as dated lines that cannot be edited | Bills and tax reports will depend on them. |
| Routing by dish, then category, then main station | A gap here means a dish nobody cooks. |

## Owner decisions

The Product Owner answered all six questions on Dec 23, 2026, and the rest of this spec follows these answers.

1. **Who sets up tables, stations and opening hours?** Decided (Dec 23, 2026): the Branch Manager for their own branch, plus Brand Manager, Administrator and Owner.
2. **Who can change service charge and tax rates?** Decided (Dec 23, 2026): only the Owner and Administrators, because a mistake affects every bill.
3. **Does service charge apply to counter pickup orders?** Decided (Dec 23, 2026): yes. Counter pickup pays the same service charge as table service.
4. **Can one branch use different tax rates for different dishes?** Decided (Dec 23, 2026): not now. One tax rate per branch, unless your accountant says some dishes need another rate.
5. **How does a dish reach its kitchen station?** Decided (Dec 23, 2026): by category, with exceptions for single dishes, and one station per dish.
6. **What happens to QR ordering outside opening hours?** Decided (Dec 23, 2026): it stops by itself, 30 minutes before closing unless the branch changes that. Staff can still take orders.
