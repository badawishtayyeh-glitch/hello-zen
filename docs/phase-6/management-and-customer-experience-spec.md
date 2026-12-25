# Hello-Zen Phase 6: Management and customer experience specification

Approved by the Product Owner, Dec 25, 2026. The living copy is the shared document; this file is a snapshot.

This phase lets guests review their visit, shows owners how their restaurants are doing, and lets Hello-Zen charge restaurants for using the app.

## Status and glossary

**Approved by the Product Owner on Dec 25, 2026, with all seven suggested answers.** Nothing is built yet. Each building step will be a separate pull request, reviewed before it touches Supabase.

| Term | What it means in simple words |
| --- | --- |
| Review | A guest’s stars and comment about one visit. |
| Case | A task to put things right after a low rating. |
| Review gating | Sending only happy guests to a public review site. It is forbidden here. |
| Dashboard | One page with the most important numbers. |
| Working day | From 5 in the morning to 5 the next morning, as in Phase 4. |
| Subscription | What a restaurant group pays Hello-Zen for using the app. |
| Grace period | Extra days after a missed payment, when everything still works. |
| Timer | A job the server runs by itself at set times, such as sending a report each morning. |

## Reviews

A guest can review a visit only after paying, so every review comes from a real bill.

```mermaid
flowchart TD
  P[Bill is paid] --> S[Guest gives stars] --> R[Review is saved]
  R --> T[Thank-you page with the public link, the same for every guest]
  R -->|1 or 2 stars| C[A case opens]
  C --> M[Branch Manager solves and closes it]
  C -->|nobody took it in 24 hours| A[Authorized Person is told]
```

**Giving a review**

- The guest’s phone shows the review page once the table’s bill is paid. For a Pager order it appears after collection.
- Guests who ordered through a waiter can scan a small QR code on the printed receipt.
- One review per phone for each visit, or one per receipt code. Both work for 7 days.
- The guest gives 1 to 5 stars. Choosing topics (food, service, speed, cleanliness, value) and writing a comment are optional.
- No account or name is needed. Hello-Zen shows the review only to the restaurant’s managers, not to the public.

**Keeping it honest**

- Nobody can edit, hide or delete a review, not even the Owner. Managers can add notes beside it.
- A brand can add its public review page, such as Google, for each branch. **Every guest sees the same link with the same words**, whether they gave 1 star or 5.
- [Google forbids asking only happy customers, discouraging bad reviews, and giving discounts for reviews](https://support.google.com/contributionpolicy/answer/7400114?hl=en). The app will offer none of these.

**Solving problems**

- A low rating opens a case for the Branch Manager, who takes it, writes what was done, and closes it. The guest may leave a phone number if they want a call back.
- If nobody takes a case within 24 hours, the Authorized Person is told.
- The Authorized Person sees reviews and cases for the whole group. They can hand this work to a Brand Manager for that brand, with or without an end date, and take it back at any time.

**As built in step 1**

- Nobody can read the review tables directly. The database checks every request, and records when a Platform Super Admin looks at reviews.
- Until step 3 adds the bell, emails and timer, a case nobody took in 24 hours is only marked in red on the Reviews screen.
- A phone number is hidden 90 days after its case is closed. Until the timer exists, it is deleted from the database the next time any review comes in or any case is closed.
- Anyone holding a receipt can use its code once, including staff. Such reviews are marked "From a receipt".
- One bill can have at most 20 reviews, and one branch at most 3 public review pages.

## Dashboard and reports

The Owner opens one page and sees all brands and branches together, then taps down to one brand, branch or day. A Branch Manager sees the same page for their branch only.

| Number | How it is counted |
| --- | --- |
| Sales | Dishes on paid bills after discounts, without service charge, tax and tips |
| Refunds | Shown on the day the money was given back, so an old day’s sales never change because of a refund |
| Service charge, tax and tips | Each on its own line, never mixed into sales |
| Bills and average bill | Number of paid bills, and sales divided by that number |
| Payment methods | Cash, card machine, CliQ and online |
| Losses to check | Discounts, bills not collected, cancelled dishes and cash drawer differences |
| Dishes | Best and worst sellers, by quantity and by sales |
| Orders | By table QR, waiter and Pager, and by hour of the day |
| Kitchen | Usual time from sending an order to ready |
| Reviews | Average stars, number of reviews, and open cases |

- Each number is compared with the same days of the week before.
- Money in different currencies is never added together. Each currency has its own total.
- Any report can be downloaded as a file that opens in Excel, or printed.

**Reports by email.** A manager can choose a daily, weekly or monthly summary for the places they manage. It arrives in the morning after the working day ends. Weeks run from Sunday to Saturday unless the Owner changes it.

**As built in step 2**

- "Reports" is a tab for the Owner, Admin, Group Manager, Authorized Person, Brand Manager, Brand Supervisor and Branch Manager. Each sees only their own places. When a Platform Super Admin asks for a report, it is recorded in History.
- A bill counts on the working day it was fully paid. Payments, tips and refunds count on the day the money moved. Different currencies are never added together.
- The comparison is with the same weekdays, one or more whole weeks earlier. A day that is still running is compared up to the same time of day.
- One report covers up to about a year. Longer than 62 days, the bars show months.
- The weakest dishes are among those sold at least once in the chosen days.
- Downloads are Excel files (days, dishes, bills, payments with refunds, reviews). Guests' phone numbers are never in them.
- "This week" starts on Sunday. Choosing another day comes with the scheduled reports in step 3.

## Notifications

A bell in the app collects everything that needs a manager’s attention. Important items can also go by email, and each person can turn emails off for most of them.

| What happened | Who is told | Bell | Email |
| --- | --- | --- | --- |
| A low rating opened a case | Branch Manager | Yes | Yes |
| A case was not taken in 24 hours | Authorized Person | Yes | Yes |
| A price request is waiting, or was decided | The person who decides, or who asked | Yes | Yes |
| A cash drawer closed with a difference | Branch Manager | Yes | No |
| A tax invoice was refused | Owner and Administrator | Yes | Yes |
| Subscription reminders | Owner | Yes | Always on |

New orders, ready dishes and guests who want to pay keep their own live signs on the work screens, as built in Phases 4 and 5.

**Sending emails**

- Supabase’s built-in email sender [allows 2 messages an hour, only to our own team, and is not meant for real use](https://supabase.com/docs/guides/auth/auth-smtp). We therefore need an email service.
- Suggested service: Resend, with [3,000 emails a month free, up to 100 a day, then 20 US dollars a month](https://resend.com/pricing.md).
- It needs an internet address (domain) that belongs to Hello-Zen. Until then the app works in a practice mode that keeps emails on a list and sends nothing.
- The same service will send staff invitations and password emails, which the pilot needs anyway.

**The timer.** [Supabase can run jobs at set times](https://supabase.com/docs/guides/cron). It will send reports and reminders, check subscriptions, and send waiting tax invoices when nobody has the app open. That last job was left open in Phase 5.

**As built in step 3**

- If a branch has no Branch Manager, a new case goes to the Authorized Person, or else to the Owner and Administrators. A cash difference goes to the Brand Manager, or else to them. So nothing stays unseen.
- After 24 hours the Authorized Person is told, and also a Brand Manager who was handed the review work.
- A refused tax invoice is told once a day per company, because one wrong key refuses every invoice.
- The timer runs every 5 minutes. Scheduled reports are made from 6 in the morning, when the working day has ended in every branch of the report. The first one comes within minutes, so the person sees what they will get. One person can have 10.
- In practice mode each person can read the emails they would have got, under the bell. Hello-Zen staff see only how many there were.
- When a real email service is added, emails already written in practice mode are not sent afterwards.
- Notifications and emails are deleted after 90 days.
- Subscription reminders come with step 4. One table more than planned: `timer_state`, one row that says when the timer ran.

## Subscriptions

A subscription is what a restaurant group pays Hello-Zen for using the app. It is separate from the money guests pay the restaurant.

```mermaid
flowchart LR
  F[Free trial, 30 days, all features] -->|pays| A[Active, paid for this period]
  F -->|trial ends without payment| G[Grace period, 14 days, all works]
  A -->|payment is late| G
  G -->|pays| A
  G -->|still unpaid| R[Read-only, see data, no new orders]
  R -->|pays| A
```

**Plans**

- A plan has a base fee that includes a number of branches, plus a fee for each extra branch. It is paid monthly or yearly.
- Hello-Zen staff create plans and prices on a Platform screen, so a price change needs no programming.
- A price change never touches a period that is already paid.
- No prices are set yet. For comparison, [Foodics, a large competitor, lists plans from 684 to 1,500 US dollars a year on its Qatar page](https://www.foodics.com/pricing). It does not say whether that is per branch.

**When a payment is late**

- The Owner is reminded 7 days before the end date, on the day, and during the grace period.
- Read-only starts at 5 in the morning, when a new working day begins, so a restaurant is never stopped during service.
- Read-only works as you decided in Phase 1: staff can log in and see their data, but nothing new can be created. No data is deleted.
- Bills that are still open can be finished and paid.
- Hello-Zen staff can extend a trial or grace period, with a reason.

**Paying Hello-Zen**

- The app makes a payment request for each period. In the first release Hello-Zen staff record the transfer when it arrives (question 5).
- Charging a card automatically needs Hello-Zen’s own account with a payment company. PayTabs, for example, [must first switch on repeat charges for the account](https://docs.paytabs.com/manuals/PT-API-Endpoints/Token-Based-Transactions/Step-2-Using-Token/Token-Based-Transactions-Recurring).
- Hello-Zen will also need to give each restaurant an official tax invoice. Your accountant should confirm how. The app stores its number beside the payment.

**Signing up without help**

- A new restaurant enters its name, the Owner’s name and an email, confirms the email, and starts the free trial.
- Limits on repeated attempts and a check against robots protect this page.
- Hello-Zen staff can switch it on and off.

## Other systems and currencies

**Other systems.** This phase offers downloads of sales, bills, payments and reviews that an accountant can open in Excel. A direct connection to another system, such as a cash register or accounting program, waits until a real restaurant names the one it uses (question 7).

**Currencies.** Every branch already has its own currency, and bills keep it. Reports show one total per currency without converting, because exchange rates change daily. Hello-Zen’s own plans start with prices in Jordanian dinar.

## Who can do what

Everyone acts only inside their own scope: a branch, a brand or the whole group.

| Role | See reviews | Work on cases | Review settings and links | See sales reports | Subscription |
| --- | --- | --- | --- | --- | --- |
| Customer Owner | Yes | Yes | Yes | Yes | See and manage |
| Customer Administrator | Yes | Yes | Yes | Yes | See only |
| Group Manager | Yes | No | No | Yes | No |
| Authorized Person | Yes | Yes | Yes, and can hand over to a Brand Manager | Yes | No |
| Brand Manager | Yes | Only when handed over | Only when handed over | Yes | No |
| Brand Supervisor | Yes | No | No | Yes | No |
| Branch Manager | Own branch | Own branch | No | Own branch | No |
| Cashier, Waiter, Kitchen Staff | No | No | No | No | No |
| Guest | Gives one for own visit | No | No | No | No |
| Platform Super Admin | Yes, recorded in the audit log | No | No | Yes, recorded in the audit log | Plans, payments and extensions |
| Platform Support Admin | No | No | No | No | No |

## Security, privacy and data

- Reports are worked out in the database with the same rules as every other screen, so nobody sees a number from outside their scope.
- Before each report email, the server checks again that the person still has that role.
- A subscription changes only through Hello-Zen staff or the timer. A restaurant cannot extend its own.
- Review handovers, case decisions, extensions and recorded payments go to the audit log.

**A lawyer should check this before real guests use it.** Jordan’s data protection law [came into force on March 17, 2024. It asks for clear consent, gives people a right to have data erased, and limits sending data to countries with weaker protection. Fines run from 1,000 to 10,000 JOD](https://www.clydeco.com/en/insights/2023/10/jordan-issues-first-personal-data-protection-law). Our database is in Ireland, and a guest’s comment or phone number can be personal data. The lawyer should also say how an erasure request fits with keeping reviews unchanged.

**Proposed new tables: 15**

| Table | One row is… |
| --- | --- |
| `reviews` | One guest’s stars, topics and comment for a visit |
| `review_settings` | One brand’s choices, such as which stars open a case |
| `review_links` | One public review page of a branch |
| `review_cases` | One case, who took it and how it ended |
| `review_case_notes` | One note on a case |
| `review_delegations` | One handover to a Brand Manager |
| `scheduled_reports` | One person’s choice of an emailed report |
| `notifications` | One message under one person’s bell |
| `notification_settings` | One person’s email choices |
| `outgoing_emails` | One email, and whether it was sent |
| `plans` | One plan with its prices |
| `subscriptions` | One restaurant group’s plan, state and dates |
| `subscription_charges` | One payment request for one period |
| `subscription_payments` | One payment received by Hello-Zen |
| `signup_requests` | One restaurant that is signing up |

**For experienced developer review:** the review page open to guests, the public sign-up page, the change to read-only, and the timer jobs.

## Scope, building steps and tests

| In this phase | Later |
| --- | --- |
| Reviews, cases and handover | Answering guests from inside the app, loyalty |
| Dashboard, reports, downloads, report emails | Advanced analysis, forecasts and AI advice |
| Bell and email notifications | Phone push notifications (before the pilot) and SMS |
| Plans, trials, grace periods, recorded payments | Automatic card charging |
| Sign-up page, switched off until launch | Vendor portal and full reservations |
| Email service in practice mode | The real email service with Hello-Zen’s domain (before the pilot) |

**Building steps**, starting after online payment, the last step of Phase 5, is merged:

1. Reviews and cases: the guest’s page, the receipt code and the managers’ screens.
2. Dashboard, reports and downloads.
3. Bell, emails, the timer and scheduled reports.
4. Plans and subscriptions, with the Platform and Owner screens.
5. The sign-up page.

**Acceptance tests**

- A guest cannot review a bill that is not paid, or review the same visit twice from one phone.
- A guest who gives 1 star and a guest who gives 5 see the same public link.
- Nobody, including the Owner, can change or delete a review.
- A low rating opens exactly one case, and a case nobody takes reaches the Authorized Person after 24 hours.
- A handover to a Brand Manager ends on its date and stops working at once when taken back.
- Sales on the dashboard equal the sum of the paid bills of that day.
- A tip never appears in sales.
- A refund today does not change last week’s sales.
- Two currencies are never added together.
- A Branch Manager sees no number from another branch, and Customer A sees nothing of Customer B.
- A person who lost their role gets no more report emails.
- The timer running twice sends each report once.
- A late payment never stops a restaurant during its working day.
- In read-only, open bills can still be paid and no data is lost.
- Recording a payment brings a read-only restaurant back at once.
- With sign-up switched off, nobody can create an account.
- All screens, emails and reports work in Arabic and English.

## Owner decisions

The Product Owner accepted every suggested answer on Dec 25, 2026. The plan above follows them.

1. **Which ratings open a case?** Suggested: 1 and 2 stars. Each brand can add 3 stars.
2. **Can an unhappy guest leave a phone number to be called back?** Suggested: yes, only if they want to, with clear consent. The number is deleted 90 days after the case is closed.
3. **How long are the free trial and the grace period?** Suggested: 30 days and 14 days. Hello-Zen staff can change both for one restaurant.
4. **What does a plan charge for?** Suggested: a base fee that includes one branch, plus a fee for each extra branch. Paying yearly costs the same as 10 months. You choose the prices before launch.
5. **How do restaurants pay Hello-Zen at first?** Suggested: by bank transfer or CliQ, recorded by Hello-Zen staff. Automatic card charging comes once there are enough customers to need it.
6. **When can restaurants sign up by themselves?** Suggested: build the page now and keep it switched off until the commercial launch. During the pilot you invite each restaurant.
7. **Do we connect to other systems now?** Suggested: no, only downloads for now. We build a connection when a real restaurant names the system it uses.

## Sources

All opened on Dec 25, 2026.

- [Rules for reviews, Google](https://support.google.com/contributionpolicy/answer/7400114?hl=en)
- [Jordan’s data protection law, Clyde & Co](https://www.clydeco.com/en/insights/2023/10/jordan-issues-first-personal-data-protection-law), a law firm’s summary from 2023, not the law itself
- [Email sending limits, Supabase](https://supabase.com/docs/guides/auth/auth-smtp)
- [Scheduled jobs, Supabase](https://supabase.com/docs/guides/cron)
- [Prices, Resend](https://resend.com/pricing.md)
- [Prices in Qatar, Foodics](https://www.foodics.com/pricing)
- [Repeat charges, PayTabs](https://docs.paytabs.com/manuals/PT-API-Endpoints/Token-Based-Transactions/Step-2-Using-Token/Token-Based-Transactions-Recurring)
