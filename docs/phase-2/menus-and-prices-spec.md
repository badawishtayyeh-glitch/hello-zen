# Hello-Zen Phase 2: Menus and prices specification

Open questions answered by the Product Owner, Dec 21, 2026; awaiting overall approval. The living copy is the shared document; this file is a snapshot.

## Purpose and status

Phase 2 lets each brand build one product catalogue, arrange it into menus, set prices, and publish those menus to its branches. Branch Managers can ask for a different price at their branch, and a Brand Manager approves or rejects it. Everything is in Arabic and English.

**Status: all questions answered; waiting for your overall approval.** Nothing has been built yet. As in Phase 1, each building step is a separate pull request that you review before it touches Supabase.

**A note on phase numbers.** The original roadmap had “Restaurant Configuration” as Phase 2 and “Menu and Pricing” as Phase 3. This spec builds menus and prices next, because nothing in it depends on tables, QR codes or kitchen stations. Those restaurant settings (tables, kitchen stations, opening hours, tax and service rates) can follow as their own step before ordering starts.

How to read it: sections 3 to 8 describe the rules in plain language. Section 9 lists the proposed database tables. Section 10 says what is in and out, how we will test it, and what an expert should review. Section 11 lists your decisions on the open questions.

## Glossary

| Term | What it means in simple words |
| --- | --- |
| Catalogue | The brand’s master list of everything it sells. Each dish or drink is entered once here. |
| Product | One thing on the catalogue, such as “Classic Burger”. It has names, a description, a photo and a brand price. |
| Category | A group of products, such as Starters, Burgers or Hot Drinks. It decides where a product shows on the menu. |
| Option group | A choice attached to a product, such as “Size” (pick one) or “Extras” (pick up to 3). |
| Option | One answer inside an option group, such as “Large, +1.500 JOD” or “Extra cheese, +0.500 JOD”. |
| Menu | A selection of catalogue products shown together, such as “All day” or “Breakfast”. The same product can sit on several menus. |
| Draft | The version of a menu that managers are still editing. Guests and staff never see a draft. |
| Publish | Turning the current draft into the live version that branches use. |
| Menu version | A frozen copy made at each publish, so we always know exactly what a branch was showing on a given day. |
| Brand price | The normal price set by the brand. It applies at every branch unless that branch has an approved override. |
| Branch override | A different price for one product or option at one branch only. It never changes the brand price. |
| Price request | A Branch Manager’s request for a branch override. It waits for approval. |
| Approval rule | A setting, made by the Owner, that decides who must approve what. |
| Delegation | Lending your approval power to someone else for a limited time, for example during your holiday. |
| Sold out | A branch switch that hides a product from ordering at that branch until it is switched back. |

## Catalogue: categories, products and options

Each brand has one catalogue, and every product is entered there once, then reused on any of that brand’s menus.

**Categories**

- A category has a name (Arabic and English), an optional description, and a display order.
- Each product belongs to one category. Moving a product to another category moves it on every menu.
- A category can be archived. Its products must be moved or archived first.

**Products**

- Name and description in Arabic and English, one photo, and the brand price.
- Optional details: calories, preparation time in minutes, and dietary tags from a fixed list (vegetarian, vegan, spicy, contains nuts, contains gluten, contains dairy, contains eggs, contains seafood).
- An internal code (SKU) the restaurant can use for its own stock or accounting. Optional, unique within the brand.
- A product is archived, never deleted, so old menu versions and, later, old orders still show what was sold.

**Option groups and options**

- An option group belongs to the brand catalogue and can be attached to many products. Example: one “Burger extras” group used by every burger.
- Each group says how many choices are allowed: a minimum and a maximum. “Size” is min 1, max 1 (must pick exactly one). “Extras” is min 0, max 3.
- Each option has a name (Arabic and English) and an extra price, which can be zero. An option can also be marked as the default choice.
- Options can be archived or marked sold out at a branch, like products.

Options inside options (for example, a combo where the drink has its own sizes) are not in Phase 2. One level of options covers sizes, extras, removals (“no onions”) and cooking preferences.

## Menus, drafts and publishing

Managers edit a draft, and nothing changes for branches until someone with publishing rights presses Publish.

**Menus**

- A brand can have several menus, for example “All day”, “Breakfast” and “Ramadan”. A small restaurant usually needs just one.
- A menu is a list of catalogue products. Its sections come from the products’ categories, in the categories’ order. Inside a section, the manager can reorder products.
- A menu can have simple opening times: which days and which hours it is shown, for example Breakfast 7:00 to 11:30 every day. A menu with no times is shown all day.

**Publishing**

1. The Brand Manager (or Owner or Administrator) edits the draft: adds or removes products, changes names, photos or brand prices.
2. They press **Publish** and can write a short note, such as “New winter drinks”.
3. The system saves a frozen menu version with a number (version 1, 2, 3…).
4. By default the new version goes to **every branch of the brand**. Before publishing, the manager can untick branches to exclude them.
5. Each branch shows the version it was last given, plus its own approved price overrides and sold-out switches.

Edits to the catalogue, including brand price changes, take effect only at the next publish. This means a manager can prepare a new price list on Monday and make it live on Friday in one step.

**Branch actions on the published menu**

- A Branch Manager can mark a product or option **sold out** at their branch, and switch it back. This takes effect at once, without publishing.
- A Branch Manager can **hide** a product at their branch, for example because the branch has no grill. Hidden products stay hidden in later versions until unhidden.
- A branch cannot add its own products in Phase 2. New products always come from the brand catalogue.

When ordering arrives in Phase 4, guests and waiters will read exactly this: the branch’s current menu version, with its overrides, hidden items and sold-out items applied.

## Prices: brand prices and branch overrides

The price a branch charges is its approved override if it has one, otherwise the brand price from its current menu version.

**Brand prices**

- Set on each product and each option by the Brand Manager, Owner or Administrator.
- Go live at the next publish (section 4).
- Stored as exact money amounts with 3 decimal places, because the Jordanian dinar has 1,000 fils (for example 4.750 JOD). We never use rounded “floating” numbers for money.
- Menu prices are the price **before** service charge and sales tax, matching the approved Jordan formula (service = subtotal × rate, then tax on subtotal + service). See open question 1.

**Branch overrides**

- Belong to one branch and one product or option. They never change the brand price or any other branch.
- Are created only by an approved price request (section 6). Nobody types an override directly, so every override has an approval behind it.
- Start on the date chosen in the request (today or later) and stay until a newer approved request replaces or removes them.
- If the brand price later changes, the branch keeps its override. The Brand Manager sees a list of branches with overrides so nothing is forgotten.
- If a product is archived, its overrides end with it.

**Currency**

- Every branch already has a currency from Phase 1. In Phase 2 all branches of one brand must use the same currency, and prices are in that currency. See open question 2.

**History**

- Every brand price change, override, request and decision is kept, with who did it and when. Bills in Phase 5 will copy the price at the moment of ordering, so later price changes never alter old bills.

## Approvals: requests, rules and delegation

Phase 2 builds the approval system for branch price changes, designed so that later phases (discounts, refunds) can reuse it.

![Only an approved request changes a branch price](price-request-flow.png)

The threshold step only applies when the Owner has switched that rule on; otherwise every Brand Manager approval goes straight to the branch price.

**A branch price request**

1. The Branch Manager picks a product or option, types the new price, a start date and a reason (required). They can also ask to remove an existing override and go back to the brand price.
2. The request is **pending**. The Branch Manager can cancel it while it is pending.
3. An approver opens it and sees the brand price, the current branch price, the requested price and the change in percent.
4. The approver **approves** or **rejects**, with an optional note (required when rejecting).
5. If approved, the override starts on the requested date. If a higher-level approval is needed (see thresholds), the request moves to that level first.
6. The Branch Manager sees the result on their requests screen.

**Safety rules**

- Nobody can approve their own request, even if they also hold an approver role.
- Only one pending request per product or option per branch at a time, so requests cannot contradict each other.
- A request that nobody decides within 14 days expires automatically, and the Branch Manager can send it again.
- Every request, decision, cancellation and expiry is written to the audit log.

**Approval rules (set by the Owner)**

- **Who approves branch requests.** Default: the Brand Manager of that brand, or the Owner or Administrator.
- **Threshold rule.** Optional: if a requested change is bigger than a set percent (for example more than 20% up or down), the request also needs Owner or Administrator approval after the Brand Manager. Off by default.
- **Brand price changes.** The handover says Brand Managers change and publish brand prices directly, so by default brand prices need no approval.
- Only the Owner can change these rules. The Owner can give an Administrator the right to change them (the “unless delegated” decision from Phase 1). That grant is audited and can be taken back.

**Delegation**

- An approver can lend their approval power to another person in the same customer, for a set period (for example during holidays).
- The other person must already work in that brand or above. Delegation never gives access to new places.
- It ends automatically on its end date (at most 30 days). The approver can end it early.
- Every decision made under delegation records both names: “approved by Ali on behalf of Sara”.

## Who can do what

Phase 2 adds six new permissions to the Phase 1 list and links them to the existing roles; no new roles are needed.

| New permission | What it allows |
| --- | --- |
| `menu.view` | See the catalogue, menus and prices within your scope |
| `catalogue.manage` | Create and edit categories, products, options and brand prices (as a draft) |
| `menu.publish` | Publish a menu version and choose which branches get it |
| `price.request` | Ask for a branch price override |
| `price.approve` | Approve or reject branch price requests |
| `branch_menu.manage` | Mark items sold out or hidden at a branch |

The existing `approval_rules.manage` permission (Owner only, unless delegated) now gets used.

| Role | View | Edit catalogue | Publish | Request branch price | Approve | Sold out / hide |
| --- | --- | --- | --- | --- | --- | --- |
| Customer Owner | All brands | Yes | Yes | No | Yes | Yes |
| Customer Administrator | All brands | Yes | Yes | No | Yes | Yes |
| Customer Group Manager | All brands | No | No | No | No | No |
| Customer Authorized Person | All brands | No | No | No | No | No |
| Brand Manager | Own brand | Yes | Yes | No | Own brand | Own brand |
| Brand Supervisor | Own brand | No | No | No | No | No |
| Branch Manager | Own branch | No | No | Own branch | No | Own branch |
| Cashier, Waiter, Kitchen Staff | Own branch | No | No | No | No | No |
| Platform Support Admin | Only in support window | No | No | No | No | No |

Owners, Administrators and Brand Managers set brand prices directly, so they have no need to request. The Phase 1 rules still apply: a suspended customer is read-only, and every action is limited to the person’s own scope. Whether Group Managers should also approve, and whether waiters or kitchen staff may mark items sold out, are open questions 5 and 7.

## Language, photos, audit and security

Phase 2 follows every Phase 1 rule; the points below are what is new.

**Arabic and English**

- Every name and description a guest or staff member reads (categories, products, option groups, options, menus) has an Arabic and an English column, as in Phase 1.
- At least one language is required. Managers see a “missing translation” badge and a list of products that still need the other language.
- Prices and numbers use Western digits (1, 2, 3) in both languages for now, so cashiers and guests never misread an amount.

**Photos**

- One photo per product, uploaded to Supabase Storage (the file storage in your dashboard).
- JPG, PNG or WebP, up to 2 MB. The app shrinks large photos before upload.
- Photos are stored in a folder per customer, protected by the same access rules as the data. Public viewing by guests comes with QR ordering in Phase 4.

**Audit log**

These actions are added to the audit log: creating, editing or archiving a category, product, option group, option or menu; every brand price change; each publish (with the branches included and excluded); sold-out and hide switches; every price request, decision, cancellation and expiry; approval rule changes; and every delegation started or ended.

**Security**

- All new tables get Row Level Security on, with rules written and tested in the same pull request, like Phase 1.
- Every new table carries `customer_id`, and brand tables also carry `brand_id`, so the database can check scope quickly.
- Approving a request and publishing a menu run as server-side database functions, so the no-self-approval, threshold and delegation checks cannot be skipped from the browser.

## Proposed tables

Phase 2 needs 15 new tables and one photo storage folder: 7 for the catalogue and menus, 4 for what each branch shows, and 4 for prices and approvals.

| Table | One row is… | Key links and fields |
| --- | --- | --- |
| `menu_categories` | One category of a brand | → brand; names and descriptions AR/EN, display order |
| `products` | One catalogue product | → brand, → category; names and descriptions AR/EN, photo, brand price, calories, prep minutes, dietary tags, SKU |
| `option_groups` | One choice, e.g. Size | → brand; names AR/EN, minimum and maximum picks |
| `options` | One answer, e.g. Large | → option group; names AR/EN, extra price, default yes/no, order |
| `product_option_groups` | “This product offers this choice” | → product, → option group, order |
| `menus` | One menu of a brand | → brand; names AR/EN, active days and hours |
| `menu_items` | “This product is on this menu” | → menu, → product, order within its section |
| `menu_versions` | One publish | → menu; version number, frozen copy of the whole menu with prices, note, published by and when |
| `branch_menus` | Which version a branch shows | → branch, → menu, → current version, excluded yes/no |
| `branch_item_status` | A sold-out or hidden switch | → branch, → product or option; sold out / hidden, set by, when |
| `branch_price_overrides` | One approved branch price | → branch, → product or option, price, start date, end date, → the request that approved it |
| `price_requests` | One branch price request | → branch, → product or option, current and requested price, reason, start date, status, requested by, decided by (and on behalf of), note |
| `approval_rules` | One rule of a customer | → customer; rule type, threshold percent, approver level, on/off |
| `approval_rule_managers` | “This Administrator may change approval rules” | → customer, → user, granted by, when |
| `approval_delegations` | One lent approval power | from user, to user, scope, start, end, ended early by |

Every table also gets the standard columns from Phase 1: `id`, `customer_id`, `created_at`, `updated_at`, `created_by`, and `archived_at` where records can be archived.

**Storage:** one private bucket, `product-photos`, with a folder per customer and the same access rules as the tables.

The frozen copy in `menu_versions` is the key design choice: it stores the whole published menu in one piece, so what a branch showed on any day can always be rebuilt exactly, even after products change.

## Scope, tests and expert review

**In and out of Phase 2**

| In Phase 2 | Not in Phase 2 (later) |
| --- | --- |
| Categories, products, option groups and options, AR/EN | Options inside options, combo meals and bundles |
| Product photos | Guest-facing menu page and QR codes (Phase 4) |
| Menus with opening times, drafts and numbered published versions | Ordering, kitchen stations and routing (Phase 4) |
| Publish to all branches with exclusions | Branch-only products |
| Brand prices and approved branch overrides | Tax and service charge rates, discounts, happy-hour prices (restaurant settings and Phase 5) |
| Price requests, approvals, thresholds, delegation | Approvals for discounts, refunds and voids (Phases 4 and 5) |
| Sold-out and hidden switches per branch | Stock and inventory counts |
| Screens for all of the above in Arabic and English | Importing a menu from Excel (could be added if you need it) |

**Acceptance tests**

We reuse the two test customers from Phase 1. Customer A gets a burger brand with 2 branches; Customer B gets a cafe brand with 1 branch.

- [ ] A user of Customer A sees none of Customer B’s products, menus, prices, requests or photos.
- [ ] A Brand Manager edits a price; branches keep the old price until Publish, then all non-excluded branches show the new one.
- [ ] An excluded branch keeps showing the previous version.
- [ ] A Branch Manager requests a branch price; the Brand Manager approves it; only that branch shows the new price and the brand price is unchanged.
- [ ] A person who holds both Branch Manager and Brand Manager cannot approve their own request.
- [ ] With a 20% threshold rule on, a 25% change needs Owner or Administrator approval after the Brand Manager.
- [ ] A delegation ends on its end date without anyone touching it, and decisions under it show both names.
- [ ] A Cashier can view the menu of their branch but cannot request, approve, edit or publish.
- [ ] Marking a product sold out at Branch A1 does not affect Branch A2.
- [ ] Prices with 3 decimals (e.g. 4.750) are stored and shown exactly.
- [ ] Every action in section 8’s audit list creates one audit entry.
- [ ] All Phase 2 screens work in Arabic (right-to-left) and English.

**For experienced developer review**

| # | Decision to review | Why it matters |
| --- | --- | --- |
| 1 | Frozen menu copies in `menu_versions` | Simple and exact for history, but the copy format must stay readable for years. |
| 2 | The approve and publish database functions | They run with extra rights, so their own checks must be airtight. |
| 3 | No-self-approval and threshold logic, including people with several roles | The most likely place for a loophole. |
| 4 | Delegation expiry done by time comparison (not a background job) | Ensures an expired delegation can never be used, even if a job fails. |
| 5 | Storage access rules for photos | Photos are files, outside the normal table rules. |
| 6 | Money stored as exact decimals with 3 places | Needed for JOD; must be handled the same way everywhere. |

## Owner decisions

All eight questions were answered by the Product Owner on Dec 21, 2026, and the rest of this spec follows these answers.

1. **Are menu prices entered before or after service charge and sales tax?** Decided (Dec 21, 2026): before. This matches the approved Jordan formula, and Amman menus commonly say “prices subject to service charge and sales tax”. The app can later also show the all-in price to guests. To check: an accountant confirms the display rule for your restaurant type.
2. **Must all branches of a brand use the same currency?** Decided (Dec 21, 2026): yes in Phase 2. A brand in two countries can be handled later with a price list per currency.
3. **What does a branch that was left out of a publish show?** Decided (Dec 21, 2026): it keeps the version it already had, until it is included in a later publish.
4. **Can Branch Managers also request prices for options (e.g. extra cheese), not only products?** Decided (Dec 21, 2026): yes, through the same request and approval steps.
5. **Who may approve branch price requests?** Decided (Dec 21, 2026): Brand Manager, Administrator and Owner. Group Managers stay view-only, as you decided in Phase 1.
6. **Should the threshold rule exist, and with what default?** Decided (Dec 21, 2026): the rule exists but is off; the Owner can switch it on and choose the percent (20% is a sensible starting point).
7. **Who can mark items sold out at a branch?** Decided (Dec 21, 2026): Branch Manager (and above) in Phase 2. Waiters and kitchen staff get this when ordering arrives in Phase 4.
8. **What is the longest a delegation can last?** Decided (Dec 21, 2026): 30 days, after which it must be renewed.
