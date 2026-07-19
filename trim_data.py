import pandas as pd

# Only the columns we actually need for risk metrics
cols = ['id', 'loan_amnt', 'funded_amnt', 'grade', 'sub_grade', 'int_rate', 'term',
        'loan_status', 'dti', 'annual_inc', 'addr_state', 'issue_d',
        'delinq_2yrs', 'total_pymnt', 'recoveries', 'home_ownership',
        'purpose', 'emp_length', 'fico_range_low', 'fico_range_high',
        'verification_status', 'last_pymnt_d']

input_file = 'accepted_2007_to_2018Q4.csv'
output_file = 'loans_2012_2017.csv'

chunks = []
total_rows_read = 0

for chunk in pd.read_csv(input_file, usecols=cols, chunksize=200000, low_memory=False):
    total_rows_read += len(chunk)

    # Keep only loans issued 2012-2017 (fully matured cohorts for reliable default rates)
    chunk = chunk[chunk['issue_d'].str.contains('2012|2013|2014|2015|2016|2017', na=False)]

    if len(chunk) > 0:
        chunks.append(chunk)

    print(f"Processed {total_rows_read:,} rows so far...")

df = pd.concat(chunks, ignore_index=True)

# Quick sanity checks before saving
print("\n--- Summary ---")
print(f"Total rows read from source: {total_rows_read:,}")
print(f"Rows after year filter (2012-2017): {len(df):,}")
print(f"Columns: {list(df.columns)}")
print(f"\nLoan status breakdown:\n{df['loan_status'].value_counts()}")
print(f"\nIssue date range: {df['issue_d'].min()} to {df['issue_d'].max()}")
print(f"\nAny duplicate IDs?: {df['id'].duplicated().sum()}")

df.to_csv(output_file, index=False)
print(f"\nSaved to {output_file}")