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
