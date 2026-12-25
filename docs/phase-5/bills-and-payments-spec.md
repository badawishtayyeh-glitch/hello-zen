# Hello-Zen Phase 5: Bills and payments specification

Approved by the Product Owner, Dec 25, 2026. The living copy is the shared document; this file is a snapshot.

This phase turns orders into bills, takes the money, and keeps a record that cannot be changed afterwards.

## Status and glossary

**Approved by the Product Owner on Dec 25, 2026, with all seven suggested answers.** Nothing is built yet. Each building step will be a separate pull request, reviewed before it touches Supabase.

| Term | What it means in simple words |
| --- | --- |
| Bill | What one table or one guest owes: their orders, discount, service charge and tax. |
| Payment | One amount from one person, by one method. A bill can have many. |
| Split | A way to work out how much each person pays. |
| Cash session | One cashier’s time with a cash drawer, from the first count to the last. |
| Refund | Money given back after a bill was paid. The original bill stays as it was. |
| Tax invoice | The official document sent to Jordan’s tax department, which returns a QR code. |
| Credit note | The official document that corrects a tax invoice after a refund. |
| Payment company | A licensed company that takes card payments online, such as PayTabs. |

## How a bill moves

```mermaid
flowchart LR
  orders[Orders at the table] --> bill[One bill] --> split[Split, if wanted] --> pay[A payment] --> full{Paid in full?}
  full -- no --> pay
  full -- yes --> paid[Bill is paid] --> invoice[Tax invoice]
```

A table’s bill is made from its orders and closes when the payments add up to the total. A Pager order keeps its own bill, which must be paid before the kitchen starts.

- Several orders at a table can go on one bill, or each guest can have their own. Every order keeps its number.
- Until the first payment, new orders at the table can still be added to the bill. After that they go on a new bill, so nobody’s share changes while people are paying.
- The amounts are the ones the guests already saw when they ordered. Cancelled dishes are left out.
- A paid bill can never be edited or deleted. A mistake is corrected with a refund, and both stay visible.
- A table with an unpaid bill cannot be freed. A Branch Manager can close such a bill as **not collected**, with a reason, for example when guests leave without paying.

## Splitting, discounts, tips and rounding

**Splitting.** Guests can mix these ways on one bill:

| Way | Example on a bill of 30.000 JOD |
| --- | --- |
| Equally | 3 people pay 10.000 each |
| By item | Sara pays for her burger and coffee |
| By quantity | Omar pays for 2 of the 5 juices |
| By amount | Lina pays 12.500, the rest stays open |
| By percentage | One person pays 40%, or 12.000 |

- An item that someone has paid for cannot be paid for again.
- When the amount does not divide exactly, the last person’s share takes the tiny difference, so the shares always add up.
- Service charge and tax follow each share.

**Discounts.** A discount is a percentage or an amount, on one dish or the whole bill, always with a reason. It lowers the price before service charge and tax. How much each role may give is question 3.

**Tips.** The guest can choose 5%, 10%, 15%, 20%, their own percentage, an amount, or no tip. Nothing is chosen in advance. A tip is shown and reported separately and is never part of the restaurant’s sales. An accountant should confirm how tips are treated for tax.

**Rounding.** Totals have three decimals, but [the smallest coin used in practice is 1 qirsh, 0.010 JOD](https://en.wikipedia.org/wiki/Jordanian_dinar). Cash amounts therefore need rounding (question 5). Card and online payments are always exact.

## Taking money

| Method | How it works | When it counts as paid |
| --- | --- | --- |
| Cash | The cashier types what the guest gave, and the app shows the change | When the cashier confirms |
| Card machine | The restaurant’s own machine takes the card, and the cashier records it with the slip number | When the cashier confirms |
| CliQ transfer | The guest sends money to the restaurant’s CliQ name, and the cashier checks the bank app | When the cashier confirms |
| Online, on the guest’s phone | The guest pays on the payment company’s own page | Only when the payment company confirms it to our server |

**Cash sessions**

- A cashier counts the drawer at the start, and can take cash only while their session is open.
- Money put in or taken out of the drawer during the day needs a reason.
- At the end the cashier types what they counted **before** the app shows what it expected. The difference is saved and cannot be hidden.
- A Branch Manager sees every session, and can close one that was forgotten.

**Refunds**

- A refund is for chosen dishes and quantities, always with a reason, and never more than was paid.
- An online payment is returned to the same card. Cash comes out of an open cash session.
- Who can refund is question 4.

**Online payments**

- [Stripe does not list Jordan among its countries](https://saree3.io/blog/payment-gateways-jordan.html). Companies that serve Jordan include PayTabs, HyperPay, Network International and MEPS.
- Each restaurant signs its own contract, and the money goes straight to its own bank account. Hello-Zen never holds guests’ money. Holding it could need a licence, which a lawyer would have to check.
- Approval of a restaurant’s account usually takes longer than the technical work, so it should start early.
- Card numbers never reach our system. They are typed only on the payment company’s page.
- Jordan is [reported to cap local card fees at 0.7% to 1.5% for most businesses and to ban adding a card fee to the bill](https://paymentreview.com/blog/jordan-card-cliq-payment-fees-2026/). The app will not offer such a fee.

**How it was built (step 6)**

We chose **PayTabs**. It serves Jordan, [gives a test profile at sign-up](https://support.paytabs.com/en/support/solutions/articles/60000710008), has its own payment page, signs its messages, and can send refunds back to the card. Only one small part of the code knows PayTabs, so another company could be added later.

Each company chooses one of four settings under **Companies > Online payment**:

| Setting | What happens |
| --- | --- |
| Off | Guests pay staff, as before |
| Practice | Our own practice page. No account and no money. Refused on the live server. |
| Test | The real PayTabs page with a test account and test cards. Refused on the live server. |
| Live | Real money. Works only on the live server. |

- A guest’s share is kept for them while they pay, for at most 12 minutes. Staff can stop waiting sooner.
- Only a message signed by PayTabs, or the answer to our own question to PayTabs, records a payment. The phone never can. The amount and the currency must match exactly.
- If the money arrives after someone else paid that share, it goes back to the card automatically.
- A refund PayTabs refuses is shown to managers under **Orders > Bills**. They can try again, or note that they gave the money back themselves.
- We send PayTabs no name, phone number or email of the guest.

**To check with a real PayTabs test account:** three decimals in JOD, the web address for Jordan, whether the page asks guests for more details, and refunds.

**Before the pilot:** each restaurant’s own PayTabs contract, the settings `ONLINE_PAYMENTS_LIVE` and `APP_URL` on the production project only, one small real payment and refund, and a timer that checks open payments and refunds also when no staff member has the app open.

## Tax invoices in Jordan

Most restaurants in Jordan must send every sale to the tax department’s system, **JoFotara**. The rules below come from software companies’ guides, not from the department itself, so an accountant must confirm them.

- [Sales of 1 JOD or more need an invoice through JoFotara](https://dddinvoices.com/learn/e-invoicing-jordan). [Some small popular restaurants with yearly sales under 75,000 JOD can be exempt](https://www.qoyod.com/blog/e-invoicing/%D8%A7%D9%84%D9%81%D9%88%D8%AA%D8%B1%D8%A9-%D8%A7%D9%84%D9%88%D8%B7%D9%86%D9%8A-%D9%84%D9%84%D9%85%D8%B7%D8%A7%D8%B9%D9%85/).
- The department checks each invoice and returns a QR code, which must be on the guest’s receipt.
- [An issued invoice cannot be edited](https://saree3.io/ar/blog/jofotara-e-invoicing-guide.html). A refund sends a credit note that names the original invoice and the reason.
- A discount on the whole bill must be spread over its dishes before sending, and credit notes work with quantities. Our discounts and refunds are designed this way from the start.
- When the internet is down, the sale continues and the invoice waits in a queue. It is sent again under the same number, never as a second invoice.
- Each company needs its own keys from the JoFotara website. They belong to the restaurant, are kept on our server only, and are never shown again after saving.

**Still to confirm with an accountant:** the sales tax rate for each kind of restaurant, how the service charge must appear on the invoice, tips, and cash rounding.

**How it was built (step 5), to show the accountant:**

- The invoice is made when the bill is fully paid. Tips are not on it. A bill closed as not collected gets no invoice.
- JoFotara has no line for a service charge, so each dish is sent with its share of the service charge in its price.
- Dishes with a tax rate of 0% are sent as exempt (code Z), not as zero-rated (code O).
- Guests are not named on the invoice. JoFotara asks for a name only above 10,000 JOD.
- One income source number per company. A company with a separate number per branch needs a small extension.

**Before the pilot:** the restaurant’s real keys, the setting `JOFOTARA_URL` on the production project only, one small live invoice checked by the accountant (JoFotara has no test system), and a timer that sends waiting invoices also when nobody has the app open.

## Who can do what

Everyone acts only inside their own scope: a branch, a brand or the whole group.

| Role | See bills | Make and split bills, take payments | Give discounts | Refund | See all cash sessions | Payment and invoice settings |
| --- | --- | --- | --- | --- | --- | --- |
| Customer Owner, Administrator | Yes | Yes | Any | Yes | Yes | Yes |
| Group Manager, Authorized Person, Brand Supervisor | Yes | No | No | No | Yes | No |
| Brand Manager | Yes | Yes | Any | Yes | Yes | No |
| Branch Manager | Yes | Yes | Up to 25% | Yes | Yes | No |
| Cashier | Yes | Yes | Up to 10% | No | Own only | No |
| Waiter | Yes | Make and split only | No | No | No | No |
| Kitchen Staff | No | No | No | No | No | No |
| Guest | Own table’s bill | Split and pay online | No | No | No | No |
| Platform Support Admin | No | No | No | No | No | No |

Every discount, payment, refund, uncollected bill and cash difference goes to the audit log.

## Security and data

Money is worked out in the database, never on a phone or in the browser.

- Pressing Pay twice, or losing the connection, can never take or record the same payment twice.
- Two people paying the last part of a bill at the same moment cannot both succeed.
- A guest’s phone saying “I paid” is never believed. Only a signed message from the payment company counts, and the amount and currency must match.
- Every bill keeps its own copy of the dishes, prices, rates and calculation rule.
- Payment and JoFotara keys are kept as server secrets. No screen, person or log can read them back.

**Proposed new tables: 14**

| Table | One row is… |
| --- | --- |
| `bills` | One bill, with its number, rates and totals |
| `bill_orders` | One order on a bill |
| `bill_items` | One dish line on a bill, with its share of the discount |
| `bill_discounts` | One discount, with its reason and who gave it |
| `bill_counters` | The last bill number of a branch |
| `payments` | One payment, with its method, tip and state |
| `payment_items` | The dishes and quantities one payment covers |
| `refunds` | One refund, with its reason |
| `refund_items` | The dishes and quantities given back |
| `cash_sessions` | One cashier’s time with a drawer |
| `cash_movements` | Money put in or taken out of a drawer |
| `billing_settings` | One brand’s discount limits and cash rounding |
| `payment_accounts` | One company’s link to a payment company or JoFotara, without the keys |
| `tax_invoices` | One invoice or credit note, its state and QR code |

**For experienced developer review before real money is taken:** the bill calculation, the online payment messages, refunds, the storage of keys, and the JoFotara link.

## Scope, building steps and tests

| In this phase | Later |
| --- | --- |
| Bills, five ways to split, discounts, tips | Vouchers, happy hours, loyalty |
| Cash, card machine and CliQ, confirmed by the cashier | Card machines connected to the app |
| Online payment, with a practice page and a test account | A real account for each restaurant (before the pilot) |
| Cash sessions and refunds | Sales reports and dashboards (Phase 6) |
| Printed and on-screen receipts | Automatic receipt printers |
| JoFotara invoices, built against a copy we make for testing | The real connection, with a restaurant’s own keys (before the pilot) |

**Building steps**

1. Bills, splitting and discounts (database).
2. Payments, tips, cash sessions and refunds (database). The Pager’s **Paid** button starts using them.
3. Cashier and waiter screens, receipts and cash sessions.
4. The guest’s bill on their phone, with splitting and tips.
5. Tax invoices and credit notes for JoFotara.
6. Online payment.

**Acceptance tests**

- [ ] With 10% and 16% rates, 10.000 of food makes a bill of exactly 12.760.
- [ ] A bill split in three equal parts adds up to exactly the total.
- [ ] A dish one guest has paid for cannot be paid for by another.
- [ ] Two orders on one bill keep their own numbers.
- [ ] Changing the tax rate or a price does not change an old bill.
- [ ] A cashier cannot give a discount above their limit.
- [ ] Pressing Pay twice on a bad connection records one payment.
- [ ] A payment message with a wrong signature or amount changes nothing.
- [ ] A paid bill cannot be edited, not even by the Owner.
- [ ] A refund is never more than what was paid.
- [ ] A cashier’s count is saved before the expected amount is shown.
- [ ] A tip never appears in sales, service charge or tax.
- [ ] A sale made without internet sends its tax invoice once, later.
- [ ] Customer A can never see a bill of Customer B.
- [ ] All screens and receipts work in Arabic and English.

## Owner decisions

The Product Owner accepted every suggested answer on Dec 25, 2026. The plan above follows them.

1. **When do we connect online payment?** Suggested: build it last in this phase with a payment company’s test account, and use a real account only before the pilot.
2. **When do we connect JoFotara?** Suggested: build it in this phase, and connect the real system before the pilot, because it needs a real restaurant’s keys.
3. **Who can give discounts?** Suggested: Cashier up to 10%, Branch Manager up to 25%, Brand Manager and above any amount. The Owner can change these limits.
4. **Who can refund?** Suggested: Branch Manager and above, with a reason.
5. **How do we round cash?** Suggested: to the nearest 0.010 JOD, for cash only, shown as its own line. The other common choice is 0.050 JOD.
6. **Who do tips belong to?** Suggested: one shared total per branch and day. The restaurant divides it as it likes, outside the app.
7. **Must a cashier open a cash session before taking cash?** Suggested: yes, so that every drawer can be checked.

## Sources

All opened on Dec 25, 2026. None is an official government page.

- [E-invoicing in Jordan, DDD Invoices](https://dddinvoices.com/learn/e-invoicing-jordan)
- [JoFotara for restaurants, Qoyod (Arabic)](https://www.qoyod.com/blog/e-invoicing/%D8%A7%D9%84%D9%81%D9%88%D8%AA%D8%B1%D8%A9-%D8%A7%D9%84%D9%88%D8%B7%D9%86%D9%8A-%D9%84%D9%84%D9%85%D8%B7%D8%A7%D8%B9%D9%85/)
- [JoFotara guide, Saree3 (Arabic)](https://saree3.io/ar/blog/jofotara-e-invoicing-guide.html)
- [Payment gateways in Jordan, Saree3](https://saree3.io/blog/payment-gateways-jordan.html)
- [Card and CliQ fees in Jordan, Payment Review](https://paymentreview.com/blog/jordan-card-cliq-payment-fees-2026/), summary only
- [How PayTabs confirms payments, Hookdeck](https://hookdeck.com/webhooks/platforms/guide-to-paytabs-webhooks-features-and-best-practices)
- [Jordanian dinar, Wikipedia](https://en.wikipedia.org/wiki/Jordanian_dinar)
