# CampusFest Sponsorship — Data Layer & Metric Definitions (Phase 1)

## Run it

```bash
python3 pipeline/ingest.py data/raw/Sponsor_Dataset.xlsx build/campusfest.db   # or a folder of source-pack CSVs
python3 pipeline/validate.py build/campusfest.db
python3 -m pytest -q tests                                                        # 16 checks, Reference A pinned
```

## Rules taken from the source guidance

| Rule | Implementation |
|---|---|
| A selected date = end of that day, IST | Cutoff `YYYY-MM-DDT23:59:59+05:30`; only records with timestamp ≤ cutoff are visible |
| Histories are full-state versions | Latest version ≤ cutoff per entity (`ROW_NUMBER` by `effective_at`, tie → `history_id`); never summed |
| Import retries repeat the same stable ID | Exact duplicate rows kept once (3 interactions, 1 qualification, 2 stage-history rows removed) |
| Same ID, different payload | First row kept, logged as an `error` in `data_quality_log` |
| Names are labels, IDs are keys | Display names checked against dimension tables, then joins use IDs only |
| Later outcomes must not leak into earlier snapshots | Every metric is computed from the as-of view; tested on the Cobalt Learning withdrawal |
| Partnership values are not bank receipts | `cash_collected_inr` is always `null` with an explanation |

## Populations (kept distinct, per the Read-me)

Outreach attempts ≠ contacts ≠ responding brands ≠ qualified brands ≠ opportunities ≠ confirmed partnerships. A brand can have several contacts, attempts and (rarely) opportunities.

## Metrics

| Metric | Definition |
|---|---|
| Brands in research | Brands with `created_at` ≤ cutoff |
| Outreach attempts | Root touch events ≤ cutoff: `outreach_sent`, `introduction_received`, `web_inbound` (each new attempt has its own `attempt_id`) |
| Follow-up attempts | Root touches that are the 2nd+ touch to the same contact within the same campaign |
| Brands contacted / replied / positive / meeting held | Distinct brands with that event ≤ cutoff |
| Qualified brands | Brands whose **latest** qualification version ≤ cutoff is `qualified` (target: `qualified_brands_goal`) |
| Opportunities created | Opportunities with `created_at` ≤ cutoff |
| Reached proposal | Opportunities with any version ≤ cutoff in `proposal_sent`, `negotiating` or `partner_confirmed` |
| Open pipeline | Latest stage in prospecting / contacted / proposal_sent / negotiating; value = `proposed_value_inr` |
| Confirmed partnerships | Latest stage `partner_confirmed` (target: `confirmed_partnerships_goal`); withdrawn deals drop out from their withdrawal date |
| Confirmed cash / in-kind value | Sum of `confirmed_value_inr` on confirmed deals, split by the opportunity's `support_type` |
| Win rate (closed) | Confirmed ÷ (confirmed + lost + withdrawn) |
| Target in force | Latest target version with `effective_at` ≤ cutoff (launch plan until 15 Mar 09:00, then revised plan) |
| Cash collected | **Not available in the source data** |

## Campaign attribution

| Measure | Campaign used |
|---|---|
| Outreach, replies, meetings, opt-outs | The campaign on each interaction (action context) |
| Qualified brands | Source campaign on the brand's latest qualification version |
| Opportunities and their value | Originating campaign fixed at opportunity creation (later channel overlap does not overwrite it) |

Brands touched by several campaigns appear under each, so per-campaign brand counts do not sum to the total. Channel groups: **warm** = introduction, web_inbound; **cold** = email, linkedin.

## Pipeline alerts

| State | Rule |
|---|---|
| At risk | Days in current stage > longest time any **won** deal spent there: prospecting 3, contacted 3, proposal 5, negotiating 2 |
| Stalled | Brand is dormant/unqualified, **or** no stage movement for 14 days, **or** median time to close from this stage exceeds days left before the festival |
| Unworked qualified brand | Latest status qualified, no opportunity yet; overdue after 4 days (every won warm brand got an opportunity within 4 days) |

Thresholds come from `stage_durations()` on the historical data and are pinned by a test, so a changed dataset that shifts them is flagged for recalibration. The synthetic data's timings are unusually uniform; treat thresholds as starting values. Alerts trigger investigation, not automatic abandonment.

## Reference A (as of 20 Apr 2025, verified)

| Metric | Value |
|---|---|
| Brands in research / contacted | 180 / 180 |
| Qualified brands (goal 55) | 60 |
| Opportunities created / reached proposal | 58 / 46 |
| Confirmed partnerships (goal 28) | 24 (20 cash, 4 in-kind) |
| Confirmed cash / in-kind value | ₹20,00,000 / ₹2,40,000 |
| Open pipeline (all cold, stale) | 26 deals, ₹14,40,000 proposed |
| Lost / withdrawn | 7 / 1 (Cobalt Learning, confirmed 25 Feb, withdrawn 20 Mar) |
| Qualified brands with no opportunity | 18 (12 warm) |
| Cash collected | Unknown — not in source |

## What the data cannot answer

Cash received or payment timing; acquisition costs, spend or team-hours; reasons deals were lost; package/tier or deliverables per deal. The copilot must say so rather than estimate.

## Validation findings on the supplied data

No errors. Info only: one confirmed-then-withdrawn deal (O006), two cold outreach events and ten qualification updates dated on/after the festival start.
