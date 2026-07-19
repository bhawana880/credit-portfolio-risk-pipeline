# Credit Portfolio Risk Metrics Pipeline

A reproducible data pipeline built on BigQuery, Python, and Power BI to compute portfolio-level credit risk metrics — default rate, delinquency rate, and vintage curves — using the Lending Club public loan dataset.

---

## 1. Overview

This project takes raw, loan-level data from Lending Club and turns it into a set of validated, documented risk metrics, visualized in an interactive Power BI dashboard. Every transformation step is captured in versioned SQL views (not ad-hoc scripts), and every key metric is independently cross-checked using a separate Python calculation.

**Tech stack:** Google BigQuery (SQL), Python (pandas, google-cloud-bigquery), Power BI (DAX)

---

## 2. Data Source

- **Source:** Lending Club public loan dataset (accepted loans, 2007–2018), obtained via a public Kaggle mirror
- **File used:** `accepted_2007_to_2018Q4.csv` (~1.7M raw rows, 150+ columns)
- **Scope decision:** filtered to loans issued **2012–2017** only

### Why 2012–2017, not the full range

Loan outcomes (Fully Paid vs. Charged Off) take years to materialize — a 60-month loan issued in 2018 won't reach a final outcome until 2023. Including recent, immature vintages in outcome-based metrics (default rate, vintage curves) creates **immature vintage bias**: the only 2018 loans with a "final" outcome by the data's snapshot date are disproportionately early, fast defaults — not a representative sample. This would artificially distort default rates for recent cohorts. 2012–2017 was chosen to ensure enough matured, fully-resolved loans for reliable rate calculations, while 2007-2011 was excluded to keep the dataset a manageable, more contemporary size.

### Columns retained (21 of 150+)

Selected to cover four purposes: loan structure and identification (`id`, `loan_amnt`, `funded_amnt`, `term`, `issue_d`), risk classification (`grade`, `sub_grade`, `fico_range_low/high`), borrower capacity signals (`annual_inc`, `dti`, `emp_length`, `home_ownership`, `verification_status`), and outcome tracking (`loan_status`, `delinq_2yrs`, `total_pymnt`, `recoveries`, `last_pymnt_d`), plus segmentation fields (`addr_state`, `purpose`).

---

## 3. Pipeline Architecture

```
Raw CSV (local)
   │  Python: column + row trimming (2012-2017 filter)
   ▼
loans_2012_2017.csv (trimmed, 1,722,891 rows)
   │  Chunked upload
   ▼
BigQuery: lending_club_raw.loans_accepted_raw   [raw table — untouched, source of truth]
   │  SQL view (transformation logic)
   ▼
BigQuery: lending_club_raw.loans_cleaned        [cleaned view — types fixed, categorized]
   │  SQL view (cumulative aggregation)
   ▼
BigQuery: lending_club_raw.vintage_curve        [vintage curve view]
   │
   ├──► Python (pandas): independent metric validation
   └──► Power BI: dashboard (Import mode, DAX measures)
```

**Design principle:** the raw table is never modified directly. All cleaning and business logic lives in SQL views, so it's centralized, auditable, and reproducible — anyone can trace exactly how a raw field became a final metric.

**Full SQL:** every query described below — the cleaning view, the vintage curve view (including the bug fix), and all metric calculations — is available in [`queries.sql`](./queries.sql), organized by section in the order they were built.

---

## 4. Transformation Logic (`loans_cleaned` view)

| Raw field | Issue | Transformation |
|---|---|---|
| `term` | Text, e.g. `" 36 months"` | Stripped to integer `term_months` (36 or 60) |
| `issue_d` | Text, e.g. `"Dec-2015"` | Parsed to `issue_date` (DATE) |
| `last_pymnt_d` | Text, sometimes blank | Parsed to `last_pymnt_date` using `SAFE.PARSE_DATE` (returns NULL instead of erroring on blanks) |
| `loan_status` | 7 raw categories | Collapsed into `loan_status_category`: Defaulted, Fully Paid, Current, Delinquent (16-30), Delinquent (31-120), Grace Period |
| — | — | `is_matured` flag: TRUE if loan reached a final outcome (Fully Paid or Defaulted) |
| — | — | `default_flag`: 1 = defaulted, 0 = fully paid, NULL = not yet matured (so `AVG(default_flag)` automatically computes the rate over matured loans only) |
| — | — | `months_on_book`: months between issuance and last payment date |

---

## 5. Metric Definitions

*(SQL implementations for every metric below are in [`queries.sql`](./queries.sql), Sections 3-5.)*


### Default Rate
**Definition:** % of matured loans (Fully Paid + Charged Off/Default) that ended in default.
**Formula:** `defaults / (defaults + fully_paid)`
**Why exclude "Current" loans:** their outcome is unknown; including them would artificially dilute the rate.
**Result:** 20.34% overall (validated in both BigQuery and Python).

### Delinquency Rate
**Definition:** % of *currently active* loans (Current + delinquency buckets) that are late right now. This is a point-in-time snapshot metric, distinct from default rate, and uses a different denominator (active loans only, excluding resolved Fully Paid/Defaulted loans).
**Result:** ~4.8% overall.

### Vintage Curve (Cumulative Default Rate by Loan Age)
**Definition:** for each issue-quarter cohort, the % of loans that had defaulted by a given age (6, 12, 18, 24, 36 months), where the denominator includes only loans old enough (relative to a snapshot date) to have reached that age — regardless of current status.

**Known limitation:** No explicit "as of" date exists in the raw data. The snapshot date is approximated as `MAX(last_pymnt_date)` across the dataset (~March 2019), which is a reasonable but imperfect proxy.

#### Bug found and fixed
The first version of this metric bucketed loans by `months_on_book` (time-to-resolution) rather than time-since-issuance. Since defaults resolve quickly and successful payoffs take a full loan term, this inverted the expected curve — default rate appeared to *decrease* with loan age. Fixed by introducing a snapshot-date-based `months_since_issuance` calculation, applied uniformly to matured and unmatured loans alike, with the denominator restricted to loans old enough to have reached each age point. Post-fix, the curve shows the expected monotonic increase (e.g., 2012 Q1: 2.06% at 6mo → 15.01% at 36mo).

### Roll Rates — Deliberately Not Built
Roll rates (delinquency stage transition probabilities) require monthly snapshots of loan status. Lending Club's dataset only provides a loan's *final* status, not a month-by-month history, making this metric infeasible to build reliably from this data source. Documented here as a known dataset limitation rather than forced with a weak approximation.

---

## 6. QA & Validation

### Row-count reconciliation
- Trimmed CSV: 1,722,891 rows → BigQuery raw table: 1,722,891 rows (verified via `COUNT(*)`, exact match after chunked upload)

### Grade-based sanity check
Default rate and delinquency rate were both independently checked for monotonicity across Lending Club's own grade scale (A→G). Both increase monotonically, confirming the metric definitions align with an independent, pre-existing risk ordering.

| Grade | Default Rate |
|---|---|
| A | 6.10% |
| B | 13.50% |
| C | 22.73% |
| D | 30.89% |
| E | 39.23% |
| F | 45.90% |
| G | 50.78% |

### Cross-language validation (BigQuery SQL vs. Python/pandas)
Every core metric was recalculated independently in Python, pulling row-level (not pre-aggregated) data from BigQuery and recomputing using pandas — a genuinely separate computation path.

| Metric | BigQuery | Python | Match |
|---|---|---|---|
| Overall default rate | 20.3% | 20.34% | ✓ |
| Default rate by grade (A-G) | monotonic | monotonic, identical values | ✓ |
| Vintage curve (2012 Q1, all age points) | 2.06% / 5.46% / 8.37% / 11.18% / 15.01% | identical | ✓ |
| Vintage curve (2012 Q2, all age points) | 2.31% / 5.62% / 9.31% / 12.23% / 15.88% | identical | ✓ |

Validation scripts and outputs saved as: `python_validation_default_by_grade.csv`, `python_validation_vintage_curve.csv`

---

## 7. Dashboard

Built in Power BI (Import mode, connected to BigQuery views). Contains:
- KPI row: total matured loans, default rate, delinquency rate, total exposure, exposure currently at risk
- Cumulative default rate by vintage age (line chart, one line per issue year)
- Default rate by grade (bar chart, sorted A→G)
- Loan volume by grade (bar chart, sorted A→G)
- Delinquency status breakdown (donut chart)

Two custom DAX measures were written for ratios not directly expressible as simple field aggregations: `Delinquency Rate` and `Delinquent Exposure`.

**Refresh model:** Import mode — data is a point-in-time snapshot, manually refreshed from BigQuery on demand (not live/streaming).

---

## 8. Known Limitations

- Snapshot date for vintage curve age calculations is approximated, not an explicit field in the source data
- Delinquency buckets are constrained by Lending Club's own grouping (31-120 days is one combined bucket; can't isolate 60 vs. 90 days precisely)
- Roll rates excluded due to lack of monthly status history
- Dataset restricted to 2012-2017 vintages; does not reflect current market conditions
