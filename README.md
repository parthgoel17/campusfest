# CampusFest Sponsorship Growth Center

**Parth Goel, RISA Labs Growth APM assignment, Challenge B (sponsorship).**

- **Live product:** https://campusfestfinal.vercel.app (no login, works in any browser)
- **Strategy:** the three-slide PDF submitted alongside this repository
- **Goal I chose:** maximise **sponsorship cash received before the festival opens** for a two-day techno-cultural festival in Mumbai.

| | Cash in hand before opening day (median, sponsors paying in about 30 days) |
|---|---|
| Repeat the 2025 playbook | ₹10.3L (likely ₹6.3–15.0L) |
| **Base target** | **₹19.8L** (likely ₹14.8–24.0L) |
| Stretch target | ₹27.4L (likely ₹23.4–30.2L) |

---

## Evaluate it in three minutes

1. Open the link. The app **replays the real 2025 campaign as of 14 March 2025, 29 days before the festival**, so there are live deals and decisions. The date in the top bar moves you through the campaign; "End of records" shows the final 2025 position.
2. Follow the **Start here** card on the Today page. It walks one complete loop from insight to action:
   - see which brands are waiting for a deal;
   - ask the copilot what to do;
   - confirm the tasks it proposes;
   - change a deal and watch every metric update.
3. Ask the copilot anything (the **Ask** box in the top bar works on every page). Questions worth trying:
   - "Which warm brands are waiting for a deal? Create tasks for the top three." It proposes tasks, and they are created only when you confirm.
   - "How much sponsorship cash have we actually collected?" It says the 2025 data holds no payments, rather than guessing.
   - "What if referrals only grow 10%?" It reruns the same forecast engine the Forecast page uses.
   - "If sponsors pay in 60 days, how much arrives before the festival?" It does the calculation and shows the sources it used.
   - Follow-ups work: it keeps the conversation.
4. **Change the data** on Deals, Brands to work, Cash, Tasks or Budget and team. Every page and the copilot read the database live.
5. **Data and audit trail** has **Reset to source data**, which restores the original dataset at any time.

---

## 1. Problem and objective

The brief asks for a growth plan and a working Growth Center for one challenge. I chose Challenge B and defined the objective as **cash received before the festival starts**, not confirmed value. A confirmed deal is a promise; money that arrives after the festival cannot fund it. This choice drives most of the design: invoicing and payment speed matter as much as winning deals.

## 2. Data sources and cleaning

**Source:** the RISA-provided 2025 sponsorship dataset (xlsx, in `data/raw/`). The festival ran 12–13 April 2025; records cover 15 January to 20 April. All brands and people are fictional.

**Traps handled** (tested in `tests/`):

| Trap | Handling |
|---|---|
| Import-retry duplicates | Exact duplicates kept once, by stable ID (3 interactions, 1 qualification, 2 stage-history rows) |
| Histories are full-state versions | Latest version on or before the snapshot; never summed |
| Snapshot dates | A date means end of that day in IST; nothing later is visible |
| Later outcomes leaking into earlier views | Every metric is computed "as of" a date. Tested on the Cobalt deal, confirmed 25 Feb and withdrawn 20 Mar |
| Confirmed value ≠ cash | Kept as four separate figures: confirmed, recorded payments, simulated demo payments, and after-festival receipts |

**What the data cannot answer:** payments and payment timing, acquisition spend, team hours, why deals were lost, and which package a deal bought. The app and the copilot say so instead of estimating.

**2025 reference position (20 Apr 2025):**

| Measure | Value |
|---|---|
| Brands contacted | 180 |
| Qualified | 60 |
| Opportunities | 58 |
| Reached proposal | 46 |
| Confirmed | 24 (20 cash worth ₹20L, 4 in-kind worth ₹2.4L) |
| Open cold deals (all stale) | 26, ₹14.4L |

The Python pipeline (`pipeline/`) and the Postgres metrics (`db/002_metrics.sql`) are checked against each other on 41 dates.

## 3. What the data shows (the research)

- **Cold outreach doesn't produce cash.** 136 cold brands and 322 touches gave 33 deals, none of which survived as cash. Follow-up messages got 0 replies from 160. The price was raised during negotiation in all 6 lost cold deals.
- **Warm routes win almost every deal they work.** Introductions and the inbound form won 24 of 25 deals (20 cash). 20 of 44 warm brands paid cash.
- **Sector barely matters.** Every sector converted warm brands to cash at a similar 38–56%. So we select sponsors by route and budget fit (₹50k–₹2L, median ₹1L), not by industry.
- **The leak is conversion, not demand.** 11 of 36 qualified warm brands never got a deal, while every won warm brand got one within 4 days of qualifying.
- **Timing:** first touch to qualified takes about 1 day, qualified to deal about 5 days, and deal to signature about 10 days. The last first touch that led to a win was 28 days before the festival; the last confirmation was 10 days before.
- **Industry split of 2025 cash deals:** consumer products 5, food and beverage 4, mobility 4, education 3, media 3, personal care 1.

## 4. Festival definition and assumptions

Facts come from the dataset. Everything else is an explicit assumption, adjustable in the app (Forecast and bets, then Model details).

| Item | Value | Type |
|---|---|---|
| Festival | Two-day techno-cultural festival in Mumbai, 2,200 expected (1,800 to 2,700) | Assumption |
| Campaign | 16 weeks (about 14 productive) against 2025's 12 | Decision (S6) |
| Team | 6 people at 10 h/week = 60 h/week (the 4 owners in the data plus 2 planned recruits) | Assumption, sized from the workload model |
| Acquisition budget | ₹1L | Assumption |
| Packages | 34, worth ₹30.5L at list price (table below) | Decision |
| In-kind | Only on stalls left unsold by cash sponsors, at most 2; never counted as cash | Policy |
| Add-on | ₹15k, offered on any package, at most 10 | S5 test |
| Premium pricing | Off: no 2025 budget reached the ₹2.5L title premium | Finding |
| Signing deadline | At least 10 days before the festival (delivery lead time) | Assumption. Allowing 5 or 3 days changes no median |
| Payment delay | Lognormal, median 10, 30 or 60 days, σ 0.6. No probability is assigned to any of the three | Assumption: there is no 2025 payment data |

The 34 packages:

| Tier | Slots | Price each |
|---|---|---|
| Title | 1 | ₹2L |
| Associate | 1 | ₹1.5L |
| Major partnership | 6 | ₹1.25L |
| Flagship event | 8 | ₹1L |
| Regular event | 10 | ₹75k |
| Activation stall | 8 | ₹50k |

## 5. The forecast model and its calculations

The code is in `web/src/lib/forecast/engine.ts`. It is the same engine for the Forecast page and the copilot, so there is one set of formulas. It runs 300 paired Monte Carlo simulations with a fixed seed.

**Funnel math for each simulated sponsor:**

1. **Arrivals.** Warm prospects arrive on days resampled from 2025's actual arrival days (±1 day).
   - Volume = 2025 volume × (1 + S3 referral uplift or S4 inbound uplift).
   - The campaign extension (S6) adds prospects over the 16 extra days, at (1 + S6 volume uplift).
2. **Qualification.** Introductions qualify with probability 0.88 and inbound with 0.80 (2025 rates).
3. **Worked.** A qualified brand gets a deal with probability 0.77 (introductions) or 0.58 (inbound).
   - S1 recovers 50% of the rest (base plan) or 80% (stretch).
   - Recovered brands close at 75% of the normal rate.
4. **Outcome.** A worked deal closes as cash with probability 0.82 or 0.86, otherwise in-kind. It must sign before the deadline.
5. **Package.** The sponsor's budget is a resampled 2025 cash deal value. Sponsors buy the most expensive package their budget covers that is still available, first come first served. If nothing fits, the sponsor is turned away.
6. **Payment.**
   - Invoice at signing.
   - Delay = exp(ln m + 0.6·z) × (1 − S2 follow-up effect).
   - The payment counts only if it lands before day 0.

**Calibration, not forced:** fed only 2025 rates and values, the model gives 20.7 cash deals and ₹20.6L against 2025's actual 20 and ₹20L. Median confirmation is 37 days before the festival, against 35. That shows calibration, not predictive accuracy.

**Deterministic check:** if 2025's 20 cash deals had each been paid exactly d days after signing, cash before the festival would have been:

| Delay | 0 days | 7 | 14 | 21 | 30 | 45 | 60 |
|---|---|---|---|---|---|---|---|
| Cash before the festival | ₹20L | ₹20L | ₹17.5L | ₹14.2L | ₹11.8L | ₹4.1L | ₹0 |

**Plan settings:**

| Lever | Base | Stretch |
|---|---|---|
| S1 recovery of unworked brands | 50% | 80% |
| S2 cut in payment delay | 10% | 25% |
| S3 referral uplift | +30% | +60% |
| S4 inbound uplift | +25% | +50% |
| S5 add-on take-up | off | 40% |
| S6 volume uplift from starting earlier | +15% | +25% |

**Results** (median cash before the festival):

| Plan | Fast payers (10 days) | Moderate (30 days) | Slow (60 days) |
|---|---|---|---|
| Repeat 2025 | ₹17.5L | ₹10.3L | ₹4.0L |
| Base | ₹26.8L | ₹19.8L | ₹10.0L |
| Stretch | ₹31.3L | ₹27.4L | ₹18.1L |

**Where the extra cash comes from.** Exact Shapley attribution over all 64 combinations of the six levers, computed per simulation on paired draws, so overlapping bets are never double-counted. These figures split the **mean** uplift, so they differ slightly from the medians above. Moderate payers:

| Lever | Base | Stretch |
|---|---|---|
| S6 Start 4 weeks earlier | ₹2.9L | ₹4.5L |
| S3 Warm referrals | ₹2.4L | ₹4.3L |
| S1 Work every qualified brand | ₹1.75L | ₹2.7L |
| S2 Invoice and chase | ₹1.2L | ₹3.0L |
| S4 Inbound page | ₹0.9L | ₹1.5L |
| S5 Add-on | ₹0 | ₹0.6L |
| **Total** | **₹9.1L** | **₹16.6L** |

**Stress tests** (also in the app):
- **No payment speed-up:** base ₹18.3L, stretch ₹24.4L. The stretch plan depends on collection discipline working.
- **Package saturation:** the stretch plan sells out the ₹50k–₹1L tiers and turns away about 17 sponsors (whose budgets total ₹15.8L). Removing S4 there costs only ₹1.2L, so S4 is capped.
- **Deposit before rights:** a deposit-before-rights pilot adds about ₹0.1L, so it is off by default.
- **Add-on take-up:** 0%, 40% and 60% give ₹26.8L, ₹27.4L and ₹27.8L.

**Workload.** Each strategy's team-hours = its own programme hours + its Shapley share of the extra work it creates:
- 0.5 h per prospect screened;
- 4 h per worked deal (tested at 2 h and 8 h);
- 1 h per invoice chased.

The attributed hours add up exactly to the plan's extra work; this is a tested invariant. The weekly load is then checked against capacity:
- **Base:** the busiest week averages 39 h (50 h in a busy week) of 60 h. It fits.
- **Stretch:** the busiest week averages 50 h (63 h in a busy week). It needs peak-week help.

The forecast assumes the work gets staffed. Capacity is checked, not enforced.

## 6. Prioritisation framework

We give no odds on how fast sponsors will pay, so I rank bets by **minimax regret**:
1. In each payment world, compare a bet's cash per team-hour with the best bet's.
2. Take the bet's worst shortfall across the three worlds.
3. The lowest worst-case shortfall ranks first.

Classes are labels on top of that ranking:
- **Robust to payment speed:** adds cash in every world and at least 5% of the uplift in each. The 5% cut-off is a judgement call.
- **Conditional:** valuable in some worlds, small in others.
- **Experimental** and **Deprioritised.**

"Robust" covers payment speed only. It does not mean robust to a bet's own assumed effect being wrong; those effects are tested separately.

| Rank | Bet | ₹ per team-hour (moderate) | Worst regret per hour | Call |
|---|---|---|---|---|
| Enabler | S6 Start 4 weeks earlier | ₹8,136 | 0 | Needs committee approval |
| 1 | S1 Work every qualified brand | ₹3,033 | ₹5,102 | Double down |
| 2 | S3 Warm referrals | ₹2,710 | ₹5,426 | Double down |
| 3 | S2 Invoice and chase | ₹2,770 | ₹6,514 | Do, as a hedge (conditional) |
| 4 | S4 Inbound page | ₹1,386 | ₹6,750 | Cap |
| 5 | S5 Add-on | stretch only | — | Test |

**Rejected:**
- cold outreach at scale (a capped 20-brand pilot only, stopped unless 4 qualify by day 14 and 1 signs by day 21);
- deposits before rights;
- premium pricing;
- raising prices mid-deal;
- selling more than 34 packages.

**Budget (₹1L):**

| Line | Amount |
|---|---|
| S3 (₹25k commission reserve, at 5% of pre-festival cash, external partners only, plus ₹20k networking) | ₹45k |
| S1 meetings and travel | ₹20k |
| S4 portal and collateral | ₹15k |
| Cold pilot | ₹10k |
| Contingency | ₹10k |

## 7. Leading indicators and thresholds

These are on slide 3, and the app tracks them. Thresholds come from the base plan's own simulated pace, so a miss means an assumption is failing.

| Signal | Scale | Change | Stop |
|---|---|---|---|
| Overall pace: signed cash deals by week 8 (2025 had 2) | 9 (base) | — | Under 6: drop stretch work |
| S1: share of qualified brands with a deal within 4 days | 90% or more | 70–90% | Under 70% |
| S3: introductions by week 10 | 18 or more | 7–11 | Under 7 |
| S4: enquiries by week 10 | 10 or more, with tiers under 90% full | 4–5 | 3 or fewer |
| S2: share of mature invoices paid within 27 days | 50% or more | 30–50% | Under 30% |

- **S1** is shown on Brands to work.
- **S2** counts only invoices at least 27 days old, so young unpaid invoices can't skew it. It is judged after 10 such invoices and is shown on Cash.
- **Package fill** per tier = (signed + each open deal's chance of closing) ÷ capacity. The chances come only from deals already closed by that date, so there is no leakage. Shown on Deals.

## 8. The product

| Page | Purpose |
|---|---|
| **Today** | Goal flow (confirmed → invoiced → collected), targets against actuals, "Do this next" with actions and "Ask why", funnel, pace chart, warm against cold |
| **Brands to work** | Qualified brands with no deal (the S1 leak). Open a deal, add a task, change status |
| **Deals** | Every deal with at-risk and stalled alerts, an Actions menu per row (stage, task, package), and live package fill |
| **Tasks** | Owners, due dates, priority, status and source (by hand, from the copilot, example). Edits save |
| **Campaigns** | Per-campaign results with a verdict chip and reasons; record a decision; create campaigns; follow-up analysis |
| **Cash** | Confirmed → invoiced → collected; invoices, payments and promised pay dates; payment speed |
| **Forecast and bets** | Summary (outcomes, drivers, ranked bets, a what-if) and Model details (Shapley, regret, workload, stress tests, calibration, every assumption). Saved settings persist and the copilot uses them |
| **Budget and team** | Budget lines and spend, team hours and allocations, capacity |
| **Data and audit trail** | Cleaning log, what the data can't tell us, every app edit, and reset |

**Copilot** (Gemini, using function calling):
- **Data access.** It has around 20 read tools over the same SQL functions the pages use: KPIs, funnel, campaigns, pipeline, cash, tasks, resources, package fill, a calculator, the forecast engine, and read-only SQL limited to 4 seconds and 200 rows.
- **Grounding.** It answers only from tool results at the date being viewed and shows which sources it checked. It separates evidence from assumptions, and says when the data cannot answer (for example, 2025 payments).
- **Actions.** It proposes tasks and campaign decisions; nothing is written until the user confirms.
- **Forecasts.** It uses the forecast engine with the user's saved settings, so it explains the plan the user is looking at. What-ifs are validated server-side.

## 9. Architecture, tools and how they were used

| Layer | Tool |
|---|---|
| Data pipeline (reference) | Python, pandas, openpyxl, SQLite |
| Database | Supabase Postgres (session pooler, port 5432). All metrics are SQL functions in `db/`, the single source of truth; row-level security is on with no public policies |
| App | Next.js 15 (App Router), TypeScript, Tailwind CSS v4, Recharts, `postgres` client. Deployed on Vercel (region bom1) |
| Copilot | Google Gemini API through `@google/genai` (gemini-3.6-flash, falling back to 3.5-flash, then 2.5-flash) |
| Testing | pytest, Node's test runner, Puppeteer end-to-end |
| Slides | PowerPoint |

**AI assistance:** I used Claude (Anthropic) as a coding and analysis assistant throughout: data cleaning, SQL, the forecast engine, the UI and tests. I made the product and strategy decisions myself, and reviewed and challenged each modelling choice. Two external reviews fed back into the model and product (for example, the premium-budget check, the in-kind cap, calibration isolation and the minimax ordering). No templates or UI kits were used. Every metric is verified by tests against an independent Python computation.

## 10. Setup

**Requirements:** Node 20+, Python 3.11+, a Supabase project and a Gemini API key.

1. **Database:** in Supabase's SQL editor, run `db/supabase_setup.sql` once. It creates the schema and functions and loads the cleaned 2025 data. Re-running it resets everything.
2. **App:**
   ```
   cd web && npm install
   ```
   Create `web/.env.local` containing:
   ```
   DATABASE_URL=postgresql://<user>:<password>@<host>:5432/postgres   # Supabase session pooler, port 5432
   GEMINI_API_KEY=<key>
   # optional: APP_PASSCODE, DEFAULT_AS_OF (default 2025-03-14), DB_POOL_MAX
   ```
   Then `npm run dev`.
3. **Deploy:** import the repository into Vercel with root directory `web`, add the same environment variables, and deploy. Open `/api/health`: every check should pass, and `plan_setup` should show 20 cash deals, 6 tiers, 34 packages and 60 team-hours.
4. **Tests:**
   ```
   CAMPUSFEST_PG_DSN=<dsn> python -m pytest tests
   cd web && npx tsx --test tests/forecast.test.ts
   ```

Secrets live only in environment variables, never in the repository.

## 11. Testing

| Suite | Tests | What it covers |
|---|---|---|
| Database | 261 | Reference A figures; Python against SQL parity on 41 dates; snapshot cutoffs and leakage; cash separation; ledger validation and concurrent payments; reset; calibration isolated from app edits; package-fill arithmetic; payment-speed measures; saved settings |
| Forecast engine | 17 | Calibration; inventory never oversold; in-kind cap; premium affordability; signing deadline; Shapley efficiency; workload reconciliation; minimax ordering; input validation |
| End to end | 40 | Opening a deal, confirming it and seeing analytics update; invoicing and payment; tasks; campaign decisions; budget and team edits; reset; forecast save, reload and validation errors; package fill; Cash measures; the Today page |

## 12. Known limitations

- **No payment data in 2025.** Collection timing is assumed (three payment worlds, no probabilities), and the payment speed-up from follow-up (S2) is unverified.
- **Strategy effects are assumptions.** For example, +30% referrals. They are sensitivity-tested, not measured. Shapley shares allocate modelled uplift; they do not prove causation.
- **Budgets come from 2025 deal values.** Sponsor willingness to pay is proxied by what 2025 sponsors paid. Add-on take-up and fulfilment cost are untested.
- **Capacity and budget don't constrain the forecast.** The forecast assumes the workload gets staffed. Individual budget lines and allocations do not change strategy effects.
- **Package fill is partly inferred.** A deal's package is inferred from its value unless set by hand. The package attribute is current, not versioned through history.
- **Late signing is ruled out by assumption.** The 10-day signing deadline is a delivery assumption.
- **The app is a shared demo.** Anyone with the link can edit; Reset restores the source data. The copilot depends on Gemini's availability and quota.
- **The replay is limited to 2025.** It covers 2025 only; the 2026 plan figures are model outputs.
