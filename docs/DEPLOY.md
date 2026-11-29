# Deploying the Growth Center (Supabase + Vercel + Gemini)

About 20 minutes. You need GitHub, Supabase, Vercel and Google AI Studio accounts (all free tiers work).

## 1. Database: Supabase

1. Create a project at supabase.com. Region: **Mumbai (ap-south-1)**. Save the database password.
2. Open **SQL Editor → New query**, paste the whole of `db/supabase_setup.sql`, and click **Run**. It creates the tables, the metric functions and the write functions, and loads the source data (about 2,000 rows). It is safe to run again: it resets the app's tables to the source data.
3. Check it worked: run `select kpis('2025-04-20');` — you should see `"confirmed_cash_value_inr": 2000000` and `"qualified_brands": 60`.
4. Copy the connection string: click **Connect** (top bar) → **Session pooler** (port **5432**). Replace `[YOUR-PASSWORD]`; URL-encode special characters (`@` → `%40`). Do not use the transaction pooler (port 6543): with this app's database driver, parameterised queries hang or fail there.

Row Level Security is enabled on every table with no policies, so Supabase's public REST API cannot read or write the data. The app connects server-side with the database role, which is not affected.

## 2. AI: Gemini

Create an API key at aistudio.google.com/apikey. The copilot tries `gemini-3.6-flash`, then `gemini-3.5-flash`, then `gemini-2.5-flash` if a model is unavailable or rate-limited. To pin one, set `GEMINI_MODEL`.

## 3. App: Vercel

1. Push the `campusfest` folder to a GitHub repository.
2. In Vercel, **Add New → Project**, import the repository, and set **Root Directory** to `web`.
3. Environment variables (see `web/.env.example`):
   - `DATABASE_URL` = the session-pooler string from step 1
   - `GEMINI_API_KEY` = your key
   - `APP_PASSCODE` = optional; leave empty for open access during review
4. Deploy. Functions run in Mumbai (`web/vercel.json`), next to the database.

## 4. Smoke test

- Open `/api/health`: every check should pass, including the two parameterised-query checks, and `tz` should be `Asia/Kolkata`. `plan_setup` should show 20 calibration cash deals, 6 package tiers, 34 packages and 60 team-hours; if not, rerun `db/supabase_setup.sql`.

Never put a real connection string, password or API key in any file in the repository. They belong only in Vercel's environment variables and in `web/.env.local`, which git ignores.

- Overview loads with 60 qualified brands, 24 confirmed partnerships and ₹20L confirmed cash at the latest date.
- Set the date to 14 Mar 2025: 15 overdue qualified brands and 13 stalled deals appear under Needs attention.
- Open the copilot and ask: "How much sponsorship cash have we actually collected?" It should say the source data has no receipts.
- Data & audit → **Reset to source data** returns everything to the original dataset.

## Run locally

```bash
# database (Docker or a local Postgres 15+)
createdb campusfest && psql campusfest -f db/supabase_setup.sql
# app
cd web && cp .env.example .env.local   # set DATABASE_URL=postgresql://localhost/campusfest and GEMINI_API_KEY
npm install && npm run dev
```

## Rebuild the seed from changed source data

If the dataset changes (xlsx export or the CSV source pack):

```bash
uv run python scripts/build_seed.py path/to/Sponsor_Dataset.xlsx   # or a folder of CSVs
# then re-run db/supabase_setup.sql (regenerate it with the concat command in docs/ or run 001–004 in order)
```

## Tests

```bash
uv run pytest -q tests                                            # Python reference (16 tests)
CAMPUSFEST_PG_DSN=postgresql://localhost/campusfest uv run pytest -q tests   # + SQL parity and write rules (244 tests)
```
