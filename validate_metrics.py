from google.cloud import bigquery
import pandas as pd

client = bigquery.Client.from_service_account_json(
    'bigquery-key.json',
    project='lending-club-risk-project'
)

# Pull the cleaned, matured-loan-only data (not pre-aggregated) 
# so we can independently recompute metrics ourselves
query = """
SELECT
  id,
  grade,
  default_flag,
  is_matured,
  loan_status_category
FROM `lending-club-risk-project.lending_club_raw.loans_cleaned`
WHERE is_matured = TRUE
"""

print("Pulling data from BigQuery...")
df = client.query(query).to_dataframe()
print(f"Rows pulled: {len(df):,}\n")

# --- Independent Check 1: Overall default rate ---
overall_default_rate = df['default_flag'].mean() * 100
print(f"Overall default rate (Python-calculated): {overall_default_rate:.2f}%")

# --- Independent Check 2: Default rate by grade ---
print("\nDefault rate by grade (Python-calculated):")
grade_summary = df.groupby('grade').agg(
    total_loans=('default_flag', 'count'),
    total_defaults=('default_flag', 'sum'),
    default_rate_pct=('default_flag', lambda x: round(x.mean() * 100, 2))
).sort_index()
print(grade_summary)

# --- Sanity check: is the pattern monotonic A -> G? ---
rates = grade_summary['default_rate_pct'].values
is_monotonic = all(rates[i] <= rates[i+1] for i in range(len(rates)-1))
print(f"\nIs default rate monotonically increasing by grade? {is_monotonic}")

# Save this summary locally too, useful for documentation/QA record
grade_summary.to_csv('python_validation_default_by_grade.csv')
print("\nSaved validation summary to python_validation_default_by_grade.csv")