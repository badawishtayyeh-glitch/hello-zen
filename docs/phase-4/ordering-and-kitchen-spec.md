# Hello-Zen Phase 4: Ordering and kitchen specification

Approved by the Product Owner, Dec 24, 2026. The living copy is the shared document; this file is a snapshot.

This phase lets guests and waiters send orders, and lets the kitchen see, prepare and finish them. QR, waiter and Pager orders all use one ordering engine.

## Status and glossary

**Approved by the Product Owner on Dec 24, 2026.** Nothing is built yet. Each building step is a separate pull request, reviewed before it touches Supabase.

Taking money in the app comes in Phase 5 (Bills and Payments). This phase records what was ordered and what it should cost.

| Term | What it means in simple words |
| --- | --- |
| Order | What one guest, or one waiter for a guest, asked for. |
| Batch | One press of “Send”. Ordering dessert later adds a second batch to the same order. |
| Item | One line of a batch, such as “2 burgers, no onions”. |
| Table session | The time one group sits at a table, from the first order until staff free the table. |
| Guest session | One guest’s phone, connected to a table for a while. No account is needed. |
| Kitchen screen | A tablet or monitor that shows a station the items it must prepare. |
| Pager | Counter ordering: order, pay, wait, then collect when the phone says it is ready. |
| Push notification | A message a phone shows even when the page is not open. |

## How an order moves

```mermaid
flowchart LR
  qr[Guest scans a table] --> kitchen[Kitchen stations]
  waiter[Waiter or cashier] --> kitchen
  pager[Pager at a counter] --> paid[Cashier confirms the payment]
  paid --> kitchen
  kitchen --> ready[Item is ready]
  ready --> served[Served or collected]
```

Table orders go straight to the kitchen. Only a Pager order waits, until the cashier presses Paid.

## Orders, table sessions and cancelling

**Every order follows the same rules**

- One table can have several independent orders, for example one per phone. Phase 5 can join them into one bill, and each keeps its own number.
- Each branch numbers its orders from 1 every working day, so staff can call out “order 27”.
- The database works out every price, option and total. The phone or tablet only says which dishes were chosen.
- Each item keeps a copy of its name, options, price and station from the moment it was sent. Later menu changes never alter it.
- Each batch also keeps the service charge and tax rates of that moment. The guest sees the full total before sending.
- A branch with no service and tax rates cannot take orders.
- If the internet drops while sending, pressing Send again never creates the same batch twice.

**Item steps**

| Step | Who moves it there |
| --- | --- |
| Waiting for payment | The system, for Pager orders only |
| Sent to kitchen | By itself, or when the cashier presses Paid |
| Preparing | Kitchen |
| Ready | Kitchen |
| Served or collected | Waiter or cashier |
| Cancelled | See below |

**Cancelling** (decided, question 3)

| Moment | Who can cancel |
| --- | --- |
| Waiting for payment (Pager) | The guest, or any waiter or cashier |
| Sent, but not started | The guest, or a waiter or cashier with a reason |
| Preparing, ready or served | Branch Manager and above, with a reason |

A cancelled item stays visible with the person, time and reason. Nothing is deleted.

**Table sessions**

- A session starts with the first order at a free table.
- It ends when staff press **Free this table**. All phones at that table are then disconnected.
- Staff can move a session to another table, for example when guests change seats.

## Guests ordering by QR

A guest scans, reads the menu, orders and follows the order, with no app and no account.

1. The guest scans the table’s code and sees the branch’s menu in Arabic or English. Sold-out dishes are marked and hidden dishes are missing.
2. They choose dishes and options, and can add a short note to each item.
3. They see the menu prices, service charge, sales tax and total, then press **Send**.
4. The page shows each item’s step until it is served, for every order at the table. They can order again at any time.

**When ordering is not possible**, the page says why in plain words: closed, paused, last orders passed, or table out of use. The menu stays visible, except when the code was replaced or the table is out of use.

**Stopping misuse.** Someone could keep a photo of a code and order from home. These protections work together:

- Staff see a notice when new guests order at a free table. If nobody is sitting there, one tap cancels the order and disconnects the phone.
- Freeing the table disconnects its phones. The next order needs a new scan.
- There are limits on how many items and batches one phone and one table can send in a short time.
- A manager can replace the table’s QR code or pause QR ordering, both already built.

The owner chose speed here: QR orders are not held for staff to confirm. A fake order can therefore reach the kitchen before anyone notices it.

**Privacy.** We ask for no name, phone number or email. A guest may type a first name so the table and the waiter know whose order it is. Everyone at the table sees the dishes, notes, names and prices, but a guest can cancel only items from their own phone. A person who scans a photo of the code during the meal could see them too. They never see earlier guests’ orders.

**Preparation time** appears only when it can be trusted: at least 20 recent orders of that dish at that branch. Otherwise the page shows none.

## Waiters and the kitchen

**Waiter and cashier screen**

- A list of tables by area shows which are free, have new guests, or have food ready.
- A waiter can open any table in their branch, take an order, add a batch and mark items served.
- Staff can order outside opening hours and while QR ordering is paused.
- A sound and a badge appear when new guests order or an item is ready.

**Kitchen screen**

- Each station sees only its own items, oldest first, with the table, options, notes and minutes waiting.
- One tap marks an item **Preparing**, the next marks it **Ready**. A wrong tap can be undone.
- A **supervisor view** shows all stations together, so one person can see when a whole order is complete.
- New items play a sound. Each screen can choose its sound or switch it off.
- A kitchen ticket can be printed from the screen with the browser’s print button. Automatic printing to a kitchen printer comes later.

**Sold out.** Waiters and kitchen staff can mark a dish sold out, as decided in Phase 2, and so can cashiers. It leaves every guest’s menu at once. If it was already in someone’s basket, they are told before sending.

**If the internet drops**, screens show a clear “not connected” bar. When it returns, they load everything they missed. Ordering with no internet at all is postponed, as the handover says.

## The Pager

The Pager is for counters: order, pay, prepare, notify, collect. It uses the same menu, prices and kitchen as tables.

- Each counter has its own permanent QR code, made and printed like a table’s.
- **The guest orders on their phone:** they scan the counter code, order, and get an order number to show the cashier.
- **The cashier takes the order:** the guest scans the counter code and types the order number and a short code, so their phone follows that order.
- Food is prepared only after the order is paid. Until Phase 5, the cashier takes the money the usual way and presses **Paid** (question 1).
- The guest is told once, when everything is ready. A branch can choose to announce items one by one.
- The cashier marks the order **Collected**.

**How the guest is told**

| Way | Works when | Cost |
| --- | --- | --- |
| Open page with sound | The page stays open on the phone | Free |
| Push notification | The guest allows it. On iPhone, only after adding the page to the Home Screen ([WebKit](https://webkit.org/?p=13878)) | Free |
| Text message (SMS), not in this phase | The guest types a phone number | About $0.44 each to Jordan with Twilio ([price page](https://www.twilio.com/en-us/sms/pricing/jo)) |

Because few guests will add a page to their Home Screen while waiting for coffee, the open page is the main way. It says “Keep this page open”. A large “Ready” screen for the counter also shows order numbers.

SMS is left out of this phase (question 6). It is expensive, and Jordan also requires the sender name to be [registered first](https://twilio.com/guidelines/jo/sms).

## Who can do what

No new roles are needed. Everyone below acts only inside their own scope: a branch, a brand or the whole group.

| Role | See orders | Take and serve orders | Kitchen steps | Sold out | Cancel after cooking starts | Set up screens and counters |
| --- | --- | --- | --- | --- | --- | --- |
| Customer Owner, Administrator | Yes | Yes | Yes | Yes | Yes | Yes |
| Group Manager, Authorized Person, Brand Supervisor | Yes | No | No | No | No | No |
| Brand Manager | Yes | Yes | Yes | Yes | Yes | Yes |
| Branch Manager | Yes | Yes | Yes | Yes | Yes | Yes |
| Cashier, Waiter | Yes | Yes | No | Yes | No | No |
| Kitchen Staff | Yes | No | Yes | Yes | No | No |
| Kitchen screen (a paired tablet) | Its kitchen items only | No | Yes | Yes | No | No |
| Platform Support Admin | Only in the support window | No | No | No | No | No |

Only cashiers and managers can press **Paid** on a Pager order. A suspended restaurant group is read-only, so its branches cannot take orders.

## Security and data

This is the first phase where people who are not signed in can reach our system, so the door is kept as small as possible.

- Guests can never read a table of the database directly. They can only call a few checked functions: open the menu, send a batch, follow the orders at their table, cancel their own items in time.
- A phone gets a long random key after scanning. The database stores only a scrambled form of it, and the key stops working when the table is freed.
- A wrong, replaced or invented code always gives the same answer, so nobody learns which codes exist.
- Photos of dishes on a published menu become visible to anyone who has the menu open. Other photos stay private.
- Every cancellation, Paid mark and paired screen goes to the audit log. The kitchen steps are kept in each order’s own history.

**Live updates.** Staff screens update by themselves through Supabase Realtime, and also check regularly in case a message was missed. Guest pages check every few seconds instead. The free Supabase plan allows [200 live connections](https://supabase.com/docs/guides/realtime/limits), enough for development but to be reviewed before the pilot.

**Proposed new tables: 12**

| Table | One row is… |
| --- | --- |
| `table_sessions` | One group’s stay at a table |
| `guest_sessions` | One guest’s phone |
| `orders` | One order, with its source and daily number |
| `order_batches` | One press of Send, with its rates and totals |
| `order_items` | One dish line, with its copied name, price, station and step |
| `order_item_options` | One chosen option of an item |
| `order_events` | One step in an order’s history |
| `order_counters` | The last order number of a branch on a day |
| `branch_devices` | One paired kitchen or counter screen |
| `pager_counters` | One counter of a branch |
| `pager_counter_codes` | One QR code of a counter, current or replaced |
| `push_subscriptions` | One phone that allowed notifications |

**For experienced developer review before real guests use it**

| Decision to review | Why it matters |
| --- | --- |
| The guest functions and their limits | Anyone on the internet can call them |
| Guest keys and paired screens | A leaked key must do very little harm |
| Prices and totals worked out in the database | Bills in Phase 5 are built on them |
| Sending twice, and two people changing one order | Lost or double orders cost money and trust |

## Scope, building steps and tests

| In this phase | Later |
| --- | --- |
| Guest menu page and QR ordering | Guest accounts and loyalty |
| Waiter and cashier ordering | Bills, splitting, tips and refunds (Phase 5) |
| Kitchen screens, sounds, printing from the screen | Automatic kitchen printers |
| Pager with a cashier’s Paid mark | Online payment (Phase 5) |
| Recovery after the internet drops | Ordering with no internet |

**Building steps**

1. Orders, batches, prices and table sessions (database).
2. Kitchen steps, cancelling and paired screens (database).
3. Waiter, cashier and kitchen screens. After this step staff can use the system from order to table.
4. The guest door: scanning, guest sessions and limits (database).
5. Guest menu and ordering pages.
6. The Pager, its counters and notifications.

**Acceptance tests**

- [ ] Customer A’s staff and guests can never see an order of Customer B.
- [ ] With 10% and 16% rates, 10.000 of food shows exactly 12.760 before sending.
- [ ] A price changed on a phone by a dishonest guest has no effect on the order.
- [ ] Pressing Send twice on a bad connection creates one batch.
- [ ] Changing a dish’s price or name does not change orders already sent.
- [ ] Two phones at one table make two separate orders. Both phones and the waiter see both, and neither phone can cancel the other’s items.
- [ ] A QR order goes straight to the kitchen, and staff see a notice when the table was free.
- [ ] After a table is freed, its old phones cannot order.
- [ ] A replaced code and an invented code give the same answer.
- [ ] A burger and a coffee from one order appear at Grill and at Bar.
- [ ] A waiter cannot cancel an item the kitchen has started, and a Branch Manager can.
- [ ] A QR order is refused when the branch is closed, paused or past last orders, and a waiter’s order is accepted.
- [ ] A kitchen screen that lost its connection shows everything it missed.
- [ ] A disconnected tablet stops working at once.
- [ ] An unpaid Pager order never reaches the kitchen.
- [ ] All screens work in Arabic (right to left) and English, on a phone and a tablet.

## Owner decisions

The Product Owner answered all seven questions on Dec 24, 2026, and the plan above follows these answers.

1. **The Pager needs payment first, but payments come in Phase 5. What do we do until then?** Decided (Dec 24, 2026): build the Pager now, with the cashier taking the money as usual and pressing Paid.
2. **Should staff confirm the first QR order at a table?** Decided (Dec 24, 2026): no. QR orders go straight to the kitchen.
3. **Who can cancel an item?** Decided (Dec 24, 2026): the guest, a waiter or a cashier until cooking starts, then only a manager with a reason.
4. **How do kitchen tablets sign in?** Decided (Dec 24, 2026): a manager pairs a tablet once with a short code. It stays on, shows only kitchen work, and can be disconnected at any time.
5. **Who frees a table?** Decided (Dec 24, 2026): waiters, cashiers and managers press “Free this table”. Sessions left open end by themselves at the end of the working day.
6. **Do we send text messages in this phase?** Decided (Dec 24, 2026): no. This covers both Pager messages and staff login by phone, which Phase 1 planned for now. Staff keep using email, and we decide again before the pilot.
7. **Can guests at one table see each other’s orders?** Decided (Dec 24, 2026): yes. Every phone at the table sees all orders of the current session.
