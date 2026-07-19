from google.cloud import bigquery

# Authenticate using the service account key file instead of gcloud CLI
client = bigquery.Client.from_service_account_json(
    'bigquery-key.json',
    project='lending-club-risk-project'
)

query = """
SELECT COUNT(*) as total_rows
FROM `lending-club-risk-project.lending_club_raw.loans_cleaned`
"""

result = client.query(query).to_dataframe()
print(result)
print("\nConnection successful!")