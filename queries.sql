-- ============================================================
-- Credit Portfolio Risk Metrics Pipeline
-- BigQuery SQL Queries
-- Project: lending-club-risk-project
-- Dataset: lending_club_raw
-- ============================================================


-- ============================================================
-- SECTION 1: DATA VALIDATION (post-upload)
-- ============================================================

-- Confirm row count after chunked upload
SELECT COUNT(*) as total_rows 
FROM `lending-club-risk-project.lending_club_raw.loans_accepted_raw`;

-- Check loan_status category breakdown and issue date range
SELECT loan_status, COUNT(*) as cnt 
FROM `lending-club-risk-project.lending_club_raw.loans_accepted_raw` 
GROUP BY loan_status 
ORDER BY cnt DESC;

SELECT MIN(issue_d), MAX(issue_d) 
FROM `lending-club-risk-project.lending_club_raw.loans_accepted_raw`;


-- ============================================================
-- SECTION 2: CLEANING VIEW
-- Fixes data types, parses dates, and categorizes loan status
-- into a clear default / delinquency framework.
-- ============================================================

CREATE OR REPLACE VIEW `lending-club-risk-project.lending_club_raw.loans_cleaned` AS

SELECT
  id,
  loan_amnt,
  funded_amnt,

  -- Clean term: " 36 months" (string) -> 36 (integer)
  CAST(TRIM(REPLACE(term, 'months', '')) AS INT64) AS term_months,

  int_rate,
  grade,
  sub_grade,
  emp_length,
  home_ownership,
  annual_inc,
  verification_status,

  -- Parse issue_d: "Dec-2015" (string) -> proper DATE
  PARSE_DATE('%b-%Y', issue_d) AS issue_date,

  loan_status,
  purpose,
  addr_state,
  dti,
  delinq_2yrs,
  fico_range_low,
  fico_range_high,
  total_pymnt,
  recoveries,

  -- Parse last_pymnt_d, allowing NULLs (some loans never received a payment)
  SAFE.PARSE_DATE('%b-%Y', last_pymnt_d) AS last_pymnt_date,

  -- Categorize raw loan_status into a clear risk framework
  CASE 
    WHEN loan_status IN ('Charged Off', 'Default') THEN 'Defaulted'
    WHEN loan_status = 'Fully Paid' THEN 'Fully Paid'
    WHEN loan_status = 'Current' THEN 'Current'
    WHEN loan_status = 'Late (31-120 days)' THEN 'Delinquent (31-120)'
    WHEN loan_status = 'Late (16-30 days)' THEN 'Delinquent (16-30)'
    WHEN loan_status = 'In Grace Period' THEN 'Grace Period'
    ELSE 'Unknown'
  END AS loan_status_category,

  -- Has this loan reached a final outcome?
  CASE 
    WHEN loan_status IN ('Charged Off', 'Default', 'Fully Paid') THEN TRUE
    ELSE FALSE
  END AS is_matured,

  -- Binary default flag: 1 = defaulted, 0 = fully paid, NULL = not yet matured
  -- Designed so AVG(default_flag) automatically computes default rate
  -- over matured loans only (NULLs are ignored by AVG)
  CASE 
    WHEN loan_status IN ('Charged Off', 'Default') THEN 1
    WHEN loan_status = 'Fully Paid' THEN 0
    ELSE NULL
  END AS default_flag,

  -- Months between issuance and last payment (proxy for loan age at resolution)
  CASE 
    WHEN SAFE.PARSE_DATE('%b-%Y', last_pymnt_d) IS NOT NULL 
    THEN DATE_DIFF(SAFE.PARSE_DATE('%b-%Y', last_pymnt_d), PARSE_DATE('%b-%Y', issue_d), MONTH)
    ELSE NULL
  END AS months_on_book

FROM `lending-club-risk-project.lending_club_raw.loans_accepted_raw`;


-- Verify the cleaning view: counts should match the raw loan_status breakdown exactly
SELECT 
  loan_status_category,
  is_matured,
  default_flag,
  COUNT(*) as cnt
FROM `lending-club-risk-project.lending_club_raw.loans_cleaned`
GROUP BY loan_status_category, is_matured, default_flag
ORDER BY cnt DESC;


-- ============================================================
-- SECTION 3: DEFAULT RATE METRICS
-- ============================================================

-- Overall portfolio default rate (matured loans only)
SELECT
  COUNT(*) AS total_matured_loans,
  SUM(default_flag) AS total_defaults,
  ROUND(AVG(default_flag) * 100, 2) AS default_rate_pct
FROM `lending-club-risk-project.lending_club_raw.loans_cleaned`
WHERE is_matured = TRUE;

-- Default rate by grade (validation checkpoint: should climb monotonically A -> G)
SELECT
  grade,
  COUNT(*) AS total_matured_loans,
  SUM(default_flag) AS total_defaults,
  ROUND(AVG(default_flag) * 100, 2) AS default_rate_pct
FROM `lending-club-risk-project.lending_club_raw.loans_cleaned`
WHERE is_matured = TRUE
GROUP BY grade
ORDER BY grade;


-- ============================================================
-- SECTION 4: DELINQUENCY RATE METRICS
-- Point-in-time snapshot: % of currently active loans that are late.
-- Different denominator from default rate (active loans, not matured loans).
-- ============================================================

-- Overall delinquency rate
SELECT
  COUNT(*) AS total_active_loans,
  COUNTIF(loan_status_category IN ('Delinquent (16-30)', 'Delinquent (31-120)', 'Grace Period')) AS total_delinquent,
  ROUND(
    COUNTIF(loan_status_category IN ('Delinquent (16-30)', 'Delinquent (31-120)', 'Grace Period')) 
    / COUNT(*) * 100, 2
  ) AS delinquency_rate_pct
FROM `lending-club-risk-project.lending_club_raw.loans_cleaned`
WHERE loan_status_category IN ('Current', 'Delinquent (16-30)', 'Delinquent (31-120)', 'Grace Period');

-- Delinquency rate by grade (same validation logic as default rate)
SELECT
  grade,
  COUNT(*) AS total_active_loans,
  COUNTIF(loan_status_category IN ('Delinquent (16-30)', 'Delinquent (31-120)', 'Grace Period')) AS total_delinquent,
  ROUND(
    COUNTIF(loan_status_category IN ('Delinquent (16-30)', 'Delinquent (31-120)', 'Grace Period')) 
    / COUNT(*) * 100, 2
  ) AS delinquency_rate_pct
FROM `lending-club-risk-project.lending_club_raw.loans_cleaned`
WHERE loan_status_category IN ('Current', 'Delinquent (16-30)', 'Delinquent (31-120)', 'Grace Period')
GROUP BY grade
ORDER BY grade;

-- Delinquency breakdown by bucket, with dollar exposure
SELECT
  loan_status_category,
  COUNT(*) AS loan_count,
  ROUND(AVG(loan_amnt), 2) AS avg_loan_amount,
  ROUND(SUM(loan_amnt), 2) AS total_exposure
FROM `lending-club-risk-project.lending_club_raw.loans_cleaned`
WHERE loan_status_category IN ('Delinquent (16-30)', 'Delinquent (31-120)', 'Grace Period')
GROUP BY loan_status_category
ORDER BY loan_count DESC;


-- ============================================================
-- SECTION 5: VINTAGE CURVE
-- Cumulative default rate by loan age, per issue-quarter cohort.
--
-- NOTE ON A BUG THAT WAS FOUND AND FIXED:
-- An earlier version of this query bucketed loans by "months_on_book"
-- (time-to-resolution) instead of time-since-issuance. Since defaults
-- resolve quickly and successful payoffs take a full loan term, that
-- version showed default rate DECREASING with age -- backwards.
-- The fix below uses a snapshot date to measure loan age uniformly
-- across matured and unmatured loans, with the denominator restricted
-- to loans old enough to have reached each age point.
-- ============================================================

CREATE OR REPLACE VIEW `lending-club-risk-project.lending_club_raw.vintage_curve` AS

WITH snapshot AS (
  SELECT MAX(last_pymnt_date) AS snapshot_date
  FROM `lending-club-risk-project.lending_club_raw.loans_cleaned`
),

loan_ages AS (
  SELECT
    lc.id,
    lc.issue_date,
    lc.default_flag,
    lc.is_matured,
    -- months since issuance, using snapshot date as "today" for all loans
    DATE_DIFF(s.snapshot_date, lc.issue_date, MONTH) AS months_since_issuance,
    -- months until this loan actually defaulted (NULL if never defaulted)
    CASE WHEN lc.default_flag = 1 THEN lc.months_on_book ELSE NULL END AS months_to_default
  FROM `lending-club-risk-project.lending_club_raw.loans_cleaned` lc
  CROSS JOIN snapshot s
)

SELECT
  EXTRACT(YEAR FROM issue_date) AS issue_year,
  EXTRACT(QUARTER FROM issue_date) AS issue_quarter,
  age_point,
  COUNT(*) AS total_loans_old_enough,
  COUNTIF(months_to_default IS NOT NULL AND months_to_default <= age_point) AS cumulative_defaults,
  ROUND(
    COUNTIF(months_to_default IS NOT NULL AND months_to_default <= age_point) 
    / COUNT(*) * 100, 2
  ) AS cumulative_default_rate_pct
FROM loan_ages,
UNNEST([6, 12, 18, 24, 36]) AS age_point
WHERE months_since_issuance >= age_point  -- only include loans old enough to have reached this age
GROUP BY issue_year, issue_quarter, age_point
ORDER BY issue_year, issue_quarter, age_point;


-- Verify the vintage curve view
SELECT * 
FROM `lending-club-risk-project.lending_club_raw.vintage_curve`
ORDER BY issue_year, issue_quarter, age_point
LIMIT 20;
