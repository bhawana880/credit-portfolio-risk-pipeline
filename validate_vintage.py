from google.cloud import bigquery
import pandas as pd

client = bigquery.Client.from_service_account_json(
    'bigquery-key.json',
    project='lending-club-risk-project'
)

# Pull row-level data needed to rebuild the vintage curve from scratch in pandas
query = """
SELECT
  id,
  issue_date,
  default_flag,
  is_matured,
  months_on_book,
  last_pymnt_date
FROM `lending-club-risk-project.lending_club_raw.loans_cleaned`
"""

print("Pulling data from BigQuery...")
df = client.query(query).to_dataframe()
print(f"Rows pulled: {len(df):,}\n")

# --- Step 1: Establish the same snapshot date used in BigQuery ---
snapshot_date = df['last_pymnt_date'].max()
print(f"Snapshot date: {snapshot_date}")

# --- Step 2: Calculate months since issuance for every loan (regardless of outcome) ---
df['issue_date'] = pd.to_datetime(df['issue_date'])
snapshot_ts = pd.Timestamp(snapshot_date)

df['months_since_issuance'] = (
    (snapshot_ts.year - df['issue_date'].dt.year) * 12
    + (snapshot_ts.month - df['issue_date'].dt.month)
)

# --- Step 3: Months to default (NaN if the loan never defaulted) ---
# Using vectorized .where() instead of row-wise .apply() - faster and avoids
# the "boolean value of NA is ambiguous" error caused by nullable Int64 columns
df['months_to_default'] = df['months_on_book'].where(df['default_flag'] == 1)

# --- Step 4: Build the cumulative vintage curve, same age points as BigQuery ---
age_points = [6, 12, 18, 24, 36]
df['issue_year'] = df['issue_date'].dt.year
df['issue_quarter'] = df['issue_date'].dt.quarter

results = []
for (year, quarter), group in df.groupby(['issue_year', 'issue_quarter']):
    for age in age_points:
        # Only include loans old enough to have reached this age point
        eligible = group[group['months_since_issuance'] >= age]
        if len(eligible) == 0:
            continue
        cumulative_defaults = ((eligible['months_to_default'].notna()) & (eligible['months_to_default'] <= age)).sum()
        rate = round(cumulative_defaults / len(eligible) * 100, 2)
        results.append({
            'issue_year': year,
            'issue_quarter': quarter,
            'age_point': age,
            'total_loans_old_enough': len(eligible),
            'cumulative_defaults': cumulative_defaults,
            'cumulative_default_rate_pct': rate
        })

vintage_python = pd.DataFrame(results)
vintage_python = vintage_python.sort_values(['issue_year', 'issue_quarter', 'age_point'])

print("\nPython-calculated vintage curve (first 10 rows):")
print(vintage_python.head(10).to_string(index=False))

# Save for direct comparison against the BigQuery vintage_curve view output
vintage_python.to_csv('python_validation_vintage_curve.csv', index=False)
print("\nSaved to python_validation_vintage_curve.csv")