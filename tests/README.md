# Tests

- `db/` : SQL checks of the database logic (roles, stock, cancellations, purchases, audit, delivery, reports, online payment).
  Run `tests/db/run.sh` against any PostgreSQL 14+ server where you are a superuser.
- `browser/` : Chromium smoke tests of every page against a stand-in backend. See the header of `run.py`.

Run both after changing `supabase/schema.sql` or the pages. They do not replace a trial with real Supabase and Razorpay (test mode).
