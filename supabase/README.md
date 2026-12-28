# Database (Supabase)

- `migrations/` holds numbered SQL files that build the database, oldest first.
  Each one is reviewed in a pull request and applied to Supabase only after the
  Product Owner approves it. Nothing here runs automatically.
- `tests/` holds checks for the migrations. `tests/run-local.sh` starts a
  brand-new throwaway Postgres on your own machine, applies every migration and
  runs the tests. It never connects to Supabase. `tests/supabase_stub.sql` fakes
  the few Supabase parts the migrations need (login roles, `auth.users`) and must
  never be run against the real project.

Run the tests (Linux/macOS with PostgreSQL 15+ installed, not as root):

    ./supabase/tests/run-local.sh

`sample-data/` fills the development database with made-up restaurants to test
with; see its README. The local tests load it too. When a migration adds
something people should be able to try, add it to `sample-data/load.sql`.

## Edge Functions (`functions/`)

Small server functions that run on Supabase. They do the few jobs the database
cannot do itself; every permission decision is still made inside the database.

| Function | What it does |
| --- | --- |
| `invite-staff` | Creates the invite (database checks the caller's rights), then sends the invite email for people who have no login yet. |
| `set-user-blocked` | Platform only: blocks or unblocks a person in the database, then locks or unlocks their login in Supabase Auth. |

`send-tax-invoices` sends the waiting tax invoices and credit notes of a branch
to JoFotara and saves the answers. Practice invoices never leave our server. Live
ones are sent only where the secret `JOFOTARA_URL` is set (production only).
Deploy it with:

    npx supabase functions deploy send-tax-invoices --use-api

`online-payments` opens the payment page for a guest, receives PayTabs' signed
messages, asks PayTabs about payments without an answer, and sends refunds. Guests
have no login and PayTabs has no key of ours, so it must be deployed with
`--no-verify-jwt`; it checks the guest's key, the staff login or the signature itself:

    npx supabase functions deploy online-payments --use-api --no-verify-jwt

Settings, on production only: `ONLINE_PAYMENTS_LIVE=yes` (live payments work, practice
and test ones are refused) and `APP_URL` (guests are only sent back to this address).
`PAYTABS_URL` is needed only if PayTabs gives another address than
`https://secure-jordan.paytabs.com`.

`run-timer` sends the waiting emails and tax invoices. The database's timer
(`pg_cron`, every 5 minutes) calls it when something waits, with a random key that
the database made itself and keeps in the Vault. The timer has no login, so:

    npx supabase functions deploy run-timer --use-api --no-verify-jwt

After the first deploy, a Platform Super Admin presses "Connect and make a test
email" once; that tells the timer the function's address. Without the secrets
`RESEND_API_KEY` and `EMAIL_FROM` emails are only written (practice mode).
`APP_URL` adds a button to the emails.

The functions get the project's secret key from Supabase automatically. It is
never stored in GitHub or in the app. Optional setting: `INVITE_REDIRECT_URL`
(the page the invite link opens; also add it to Authentication > URL
Configuration > Redirect URLs).

The invite email text (Arabic + English) is in `templates/invite.html`.

Run the function tests (needs [Deno](https://deno.com)):

    deno test supabase/functions/tests/
