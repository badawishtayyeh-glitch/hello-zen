# Hello-Zen Phase 1: Platform Foundation specification

Approved by the Product Owner, Dec 20, 2026. The living copy is the shared document; this file is a snapshot.

## Purpose and status

Phase 1 builds the foundation every later module stands on: who the customers are, how their restaurants are organized, who can log in, and what each person is allowed to see and do. It adds no menus, orders or payments yet.

**Status: approved by the Product Owner on Dec 20, 2026.** Nothing has been built yet. Each building step (migration file or code) is a separate pull request that the Product Owner reviews before it touches Supabase.

How to read it: sections 3 to 9 describe the rules in plain language. Section 10 lists the proposed database tables. Sections 11 to 14 say what is in and out of Phase 1, how we will test it, what an experienced developer should review, and the decisions you made on the open questions.

## Glossary

| Term | What it means in simple words |
| --- | --- |
| Tenant | One paying customer account and everything inside it. Tenants must never see each other’s data. |
| Multi-tenant | One app and one database shared by many customers, kept apart by rules. |
| Table (database) | A sheet of rows and columns, like an Excel tab. Each row is one record, such as one brand. |
| Primary key / ID | A unique, never-changing number-like code for each row, so other tables can point to it. |
| Foreign key | A column that points to a row in another table, for example a branch pointing to its brand. |
| Authentication | Proving who you are (logging in). |
| Authorization | Deciding what a logged-in person is allowed to do. |
| Role | A named bundle of permissions, such as Branch Manager. |
| Assignment | Linking a person to a role at a specific place, such as “Branch Manager of the Abdoun branch”. |
| Scope | The part of the organization an assignment covers: the whole customer, one brand, or one branch. |
| RLS (Row Level Security) | A rule inside the database that hides every row a person is not allowed to see, even if the app has a bug. |
| Migration | A saved, numbered script that changes the database structure. It is kept in GitHub so every change is reviewed and repeatable. |
| Audit log | A permanent diary of important actions: who did what, when, and what changed. |
| Soft delete | Marking a record as archived instead of erasing it, so history stays intact. |
| JWT / session token | The digital pass your browser carries after login. The database reads it to know who you are. |

## Organization hierarchy

Every piece of restaurant data will belong to exactly one customer account, and the hierarchy below decides who can reach it.

1. **Platform**: Hello-Zen itself. Only Hello-Zen staff work at this level.
2. **Customer** (restaurant group): the paying account. Everything below belongs to one customer.
3. **Legal entity** (optional): a registered company owned by the customer, with its own name and tax number. A customer can have none, one or many.
4. **Brand**: a restaurant concept, such as a burger brand or a cafe brand. Belongs to exactly one customer. Can optionally be linked to one legal entity of that same customer.
5. **Branch**: one physical location. Belongs to exactly one brand.

Rules the system will enforce:

- A brand can only be linked to a legal entity of its own customer, never another customer’s.
- A branch inherits its customer through its brand, so it can never “jump” to another customer.
- A single restaurant uses the same structure: one customer, one brand, one branch. The app can hide the extra levels for small customers so it feels simple.
- Moving a brand to another customer is not allowed in Phase 1. If ever needed, Platform staff would do it as a controlled, audited operation.
- Records are archived, not deleted, so past orders and bills always keep their branch and brand.

Each branch will also store basic settings later modules need: country, city, time zone, currency, and contact details. Tax and service-charge rules come in Phase 2.

## Users: one login, many assignments

A person has one login for life, and each job they hold is a separate assignment.

- **User profile**: one per real person. Holds name (Arabic and English), email, phone, preferred language and an active/blocked flag. The password is never stored by us; Supabase Auth handles it.
- **Assignment**: one row per role a person holds at one place. Example: Sara is *Cashier* at Branch A and *Waiter* at Branch B. That is one login and two assignments.
- An assignment has a start date, an optional end date, and who granted it. Ending an assignment removes access immediately but keeps the history.
- When a person with several assignments logs in, the app asks which branch or brand they want to work in, and remembers their last choice.
- A person can work for more than one customer (for example a consultant). Each customer only ever sees the assignments inside its own account, never the person’s work elsewhere.
- Restaurant guests ordering by QR do **not** get user accounts in Phase 1. Guest sessions arrive in Phase 4.

**Inviting staff**: an authorized manager enters the person’s email and picks role + place. The person receives an invite email, sets a password, and lands in the right workspace. If the email already has a Hello-Zen login, the new assignment is simply added to it.

## Roles and scoped permissions

Permission = role + scope: what you can do depends on your role, and where you can do it depends on the place your assignment covers. A role at a higher level automatically covers everything below it (a Brand Manager covers all that brand’s branches).

| Role | Scope level | What they can do in Phase 1 |
| --- | --- | --- |
| Platform Super Admin | Platform | Create customer accounts, suspend accounts, manage Platform staff. Full access, every action audited. |
| Platform Support Admin | Platform | View a customer’s data only while that customer has opened a time-limited support window. Read-only; every view audited; no access to future payment details. |
| Customer Owner | Customer | Everything inside their customer: legal entities, brands, branches, staff, roles. Cannot be removed by anyone below them. |
| Customer Administrator | Customer | Same day-to-day management as Owner, except three things the Owner keeps: adding or removing Owners, changing approval rules (unless delegated), and closing the account or managing its subscription. |
| Customer Group Manager | Customer | View all brands and branches; invite and manage branch-level staff. Cannot change brands, legal entities, Owners, Administrators or Brand Managers. |
| Customer Authorized Person | Customer | Oversees reviews across the group (used from Phase 6). In Phase 1: view-only on the organization. |
| Brand Manager | Brand | Edit their brand and its branches; invite and manage branch staff in that brand. |
| Brand Supervisor (optional) | Brand | View-only on the brand and its branches in Phase 1. |
| Branch Manager | Branch | Edit their branch details; invite Cashiers, Waiters and Kitchen Staff to their branch. |
| Cashier | Branch | Log in to their branch. Real powers arrive with billing (Phase 5). |
| Waiter | Branch | Log in to their branch. Real powers arrive with ordering (Phase 4). |
| Kitchen Staff | Branch | Log in to their branch. Real powers arrive with the kitchen display (Phase 4). |

Vendor roles and Restaurant Guest are **not** part of Phase 1.

Two safety rules apply to staff management:

- **No escalation**: a person can only give roles at or below their own level, and only inside their own scope. A Branch Manager can never create a Brand Manager.
- **Owner protection**: every customer must always have at least one active Customer Owner, so the account can never be locked out.

Permissions will be stored as a fixed list of named actions (for example `branch.edit`, `staff.invite`) linked to each role. This lets later phases add actions without redesigning the system. Custom roles defined by customers are out of scope for Phase 1.

## Login (authentication)

Staff will log in with email and password through Supabase Auth, the login service built into Supabase. We never see or store passwords.

- **Sign in** with email + password. **Forgot password** sends a reset link by email.
- **Invite only**: there is no public “sign up” page for staff. New customers are created by Platform staff; staff are invited by their managers. This stops strangers from creating accounts.
- **Email confirmation** is required before first login.
- **Two-step verification (MFA)** with an authenticator app: required for Platform staff, always optional (and recommended) for Customer Owners and Administrators.
- **Session length**: staff stay logged in on their device; a blocked user or ended assignment loses access at their next action.
- **Language**: the login screens follow the browser language and can be switched between Arabic and English.
- **Login by phone number / SMS** and **Google sign-in** are possible later but not in Phase 1 (see open questions).
- Shared kitchen or cashier tablets that stay logged in all day are a Phase 4 topic; Phase 1 assumes personal logins.

Emails in development will use Supabase’s built-in sender, which is limited to a few emails per hour. Before pilot (Phase 7) we will connect a proper email service.

## Keeping customers’ data separate

Two independent locks protect every customer’s data, so a mistake in one is still caught by the other.

**Lock 1: Row Level Security (RLS) in the database.**

- Every table that holds customer data carries a `customer_id` column.
- RLS is switched on for every table, with no exceptions. A table with RLS on and no rules shows nothing to anyone, which is the safe default.
- Each table gets written rules such as: “you may see a branch row only if you hold an active assignment on that branch, its brand, or its customer”.
- These rules use a few small, well-tested helper functions (for example “does this user have permission X at place Y?”), so the logic is written once and reused.
- Your project already has “automatic RLS on new tables” on and “automatic API access” off. We keep both settings: every new table must be explicitly opened, with rules, in a reviewed migration.

**Lock 2: Backend checks for sensitive actions.**

- Actions that change permissions or create accounts (create a customer, invite staff, change a role, block a user) run through server-side functions, not directly from the browser.
- Those functions re-check the caller’s permission, apply the no-escalation and owner-protection rules, and write the audit log in the same step.

**Keys and secrets.**

- The browser only ever holds the *publishable* key, which can do nothing that RLS does not allow.
- The *secret* (service role) key, which bypasses RLS, is never put in the app, in GitHub, or in chat. It lives only in Supabase’s server-side settings.

**Proving it works.** Every RLS rule gets automated tests that log in as different test users and confirm they see exactly what they should and nothing more (section 12).

## Audit logging

Every important change in Phase 1 is written to an audit log that nobody, including the Customer Owner, can edit or delete.

Each entry records:

- **Who**: the user, and which assignment they were acting under.
- **What**: the action, for example `branch.updated` or `staff.role_granted`.
- **Where**: customer, and brand/branch if relevant.
- **When**: exact time (stored in UTC, shown in the branch’s time zone).
- **Before and after**: the old and new values of the changed fields.

Phase 1 actions that are logged: creating, editing or archiving a customer, legal entity, brand or branch; inviting staff; granting, changing or ending an assignment; blocking or unblocking a user; and every action taken by Platform staff inside a customer account.

Who can read it: the Customer Owner and Administrator see their own customer’s log; Platform Super Admins see all. Logins and failed logins are kept by Supabase Auth’s own log. Audit entries are kept for at least 7 years.

## Arabic and English data

Any name or text that guests or staff read will be stored in both Arabic and English from day one.

- **Two columns per text field**, for example `name_en` and `name_ar`. This is simple to read, query and validate, and fits our two required languages. (If more languages are ever needed, we can switch to a flexible format later; see the developer review list.)
- **At least one language required** when saving; the app shows the other language if one is missing, and highlights missing translations to managers.
- **Applies to**: customer, legal entity, brand and branch names; branch address; user display names.
- **Not translated**: emails, phone numbers, tax numbers and codes.
- **Each user has a preferred language** (`ar` or `en`), which sets the screen direction (right-to-left for Arabic) and the language of invite emails.
- **Text is stored as typed**, never auto-translated in Phase 1.

## Proposed tables

Phase 1 needs 11 tables: 4 for the organization, 5 for people and permissions, and 2 for invites and the audit log.

![Phase 1 tables and how they link](tables-diagram.png)

Arrows run from a parent to the rows that belong to it. The highlighted assignments table is the heart of security: it says which person holds which role, and where.

| Table | One row is… | Key links and fields |
| --- | --- | --- |
| `customers` | One customer account (restaurant group) | Names AR/EN, status (trial, active, suspended), default country and currency, support window open until (date/time, set by the customer) |
| `legal_entities` | One registered company of a customer | → customer; names AR/EN, registration number, tax number, country |
| `brands` | One restaurant brand | → customer; → legal entity (optional, same customer only); names AR/EN, logo |
| `branches` | One location | → brand, → customer (copied for fast, safe RLS); names and address AR/EN, country, city, time zone, currency, phone |
| `user_profiles` | One real person | Same ID as their Supabase login; names AR/EN, phone, preferred language, active/blocked |
| `roles` | One of the 12 Phase 1 roles | Fixed list; scope level (platform, customer, brand, branch) |
| `permissions` | One named action, e.g. `staff.invite` | Fixed list with a short description |
| `role_permissions` | “This role may do this action” | → role, → permission |
| `assignments` | One person holding one role at one place | → user, → role, → customer, → brand (if brand-level or below), → branch (if branch-level); starts, ends, granted by |
| `invitations` | One pending staff invite | Email, intended role and place, invited by, expiry, accepted/cancelled |
| `audit_log` | One recorded action | Who, what, where, when, before/after values; insert-only |

Every table also gets standard columns: a unique `id`, `created_at`, `updated_at`, `created_by`, and `archived_at` (for soft delete) where records can be archived.

The tables will be created through numbered migration files in the repo, one pull request at a time, each reviewed and approved by you before it touches the Supabase dev project.

## In scope and out of scope

| In Phase 1 | Not in Phase 1 (later phase) |
| --- | --- |
| The 11 tables above, with RLS on all of them | Menus, products, prices (Phase 3) |
| Login, logout, forgot password, invite acceptance | Guest QR sessions and guest accounts (Phase 4) |
| Platform screens: create and suspend customers | Orders, kitchen display, Pager (Phase 4) |
| Customer screens: manage legal entities, brands, branches | Bills, payments, VAT and service charge (Phase 5) |
| Staff screens: invite, assign roles, end assignments, block users | Approval rules and delegation (Phase 3 onward) |
| Workspace switcher for people with several assignments | Reviews, reports, subscriptions and billing of customers (Phase 6) |
| Audit log viewer for Owners and Platform admins | Custom roles, SMS or Google login, vendor portal |
| Arabic and English screens with right-to-left layout | Staging and Production environments (set up before pilot) |
| Automated tests for permissions and data separation | Monitoring with Sentry (added before pilot) |

Phase 1 runs only on the development Supabase project with test data. No real customer data is entered until the pilot.

## Acceptance tests

Phase 1 is accepted when every test below passes, both as an automated test and in a short demo to you. The tests use two made-up customers: **Customer A** (2 brands, 3 branches, one legal entity) and **Customer B** (1 brand, 1 branch).

**Data separation**

- [ ] A user of Customer A sees none of Customer B’s legal entities, brands, branches, staff or audit entries, even when calling the database directly with their login.
- [ ] A brand of Customer A cannot be linked to a legal entity of Customer B.
- [ ] A logged-out visitor can read nothing.

**Roles and scope**

- [ ] A Branch Manager of Branch A1 sees and edits Branch A1 only, not A2.
- [ ] A Brand Manager sees every branch of their brand and none of the other brand.
- [ ] A Cashier cannot edit their branch or invite staff.
- [ ] One login holding Cashier at A1 and Waiter at A2 can switch between both and sees only those two.
- [ ] Ending an assignment removes that access at the person’s next action.

**Staff management safety**

- [ ] A Branch Manager cannot grant Brand Manager or any role outside their branch.
- [ ] The last active Customer Owner cannot be removed, blocked or downgraded.
- [ ] A blocked user cannot log in.

**Login**

- [ ] Invited person receives the email, sets a password, and lands in the right workspace.
- [ ] Inviting an email that already has a login adds the assignment without a second account.
- [ ] Forgot password works; there is no public sign-up page.
- [ ] Platform staff cannot log in without two-step verification.

**Audit and language**

- [ ] Each Phase 1 action listed in the Audit section creates one log entry with correct before/after values.
- [ ] No user, including the Owner, can change or delete an audit entry.
- [ ] All Phase 1 screens work in Arabic (right-to-left) and English; names show in the user’s language.

## For experienced developer review

These decisions protect every customer’s data, so an experienced database/security developer should check them before Phase 1 goes beyond the dev project.

| # | Decision to review | Why it matters |
| --- | --- | --- |
| 1 | The RLS rules and the helper functions they use | One wrong rule can expose one restaurant’s data to another. |
| 2 | Copying `customer_id` onto every table (instead of looking it up through parents) | Faster and simpler rules, but the copies must never disagree; needs database checks. |
| 3 | Server-side functions that run with elevated rights (invite, grant role, block user) | They bypass RLS by design, so their own checks must be airtight. |
| 4 | No-escalation and last-Owner protection logic | Prevents privilege grabs and account lock-out. |
| 5 | Platform Support Admin access to customer data | Must be limited, audited, and ideally time-boxed. |
| 6 | Audit log being truly insert-only | Tamper-proof history is a legal and trust requirement. |
| 7 | Two columns per language vs a flexible translation format | Hard to change after many tables exist. |
| 8 | MFA policy and session length | Balances security against busy restaurant staff. |

I will write each of these with clear comments and tests so a reviewer can check them quickly.

## Owner decisions

All 8 open questions were answered by the Product Owner on Dec 20, 2026. The rest of this spec reflects these answers.

1. **Who creates new customer accounts?** Decided (Dec 20, 2026): only Platform staff create customer accounts in Phase 1; self-service sign-up with a free trial comes with subscriptions (Phase 6).
2. **What can a Customer Administrator NOT do that an Owner can?** Decided (Dec 20, 2026): only the Owner can add or remove Owners, change approval rules (unless delegated), and close the account or manage its subscription. Administrators can do everything else.
3. **What exactly do Customer Group Manager and Brand Supervisor do?** Decided (Dec 20, 2026): Group Manager views every brand and branch and manages branch-level staff only (Branch Managers, Cashiers, Waiters, Kitchen Staff); Brand Supervisor is view-only on their brand in Phase 1.
4. **Should two-step verification be required for Customer Owners?** Decided (Dec 20, 2026): always optional for Customer Owners and Administrators; the app will recommend turning it on. Required only for Platform staff.
5. **Do staff need to log in with a phone number instead of email?** Many restaurant staff may not use email. Decided (Dec 20, 2026): email login in Phase 1; phone/SMS login added in Phase 4.
6. **Can Platform Support Admins see customer data at any time, or only when the customer grants access?** Decided (Dec 20, 2026): only during a time-limited support window that the customer’s Owner or Administrator turns on; access closes automatically and every view is audited. Super Admin emergency access stays possible and is always audited.
7. **How long should audit logs be kept?** Decided (Dec 20, 2026): keep at least 7 years. To do: a legal adviser or accountant confirms the Jordan minimum.
8. **Does each legal entity need more than name, registration and tax number now?** Decided (Dec 20, 2026): basics only in Phase 1 (name AR/EN, registration number, tax number, country); invoicing details come with Phase 5.
9. **What is a suspended customer blocked from?** Decided (Dec 21, 2026): a suspended customer is read-only. Its staff can still log in and see their data, reports and audit log, but cannot create, edit, invite or give roles until Platform staff reactivate the account. Platform staff are not limited.
