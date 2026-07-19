import pandas as pd
import os

input_file = 'loans_2012_2017.csv'
output_dir = 'chunks'
os.makedirs(output_dir, exist_ok=True)

# ~291MB across ~1.72M rows means roughly 170 bytes/row
# Aiming for ~70MB per chunk to stay safely under BigQuery's 100MB upload limit
chunk_size = 400000  # rows per chunk

for i, chunk in enumerate(pd.read_csv(input_file, chunksize=chunk_size, low_memory=False)):
    output_path = os.path.join(output_dir, f'chunk_{i:03d}.csv')
    chunk.to_csv(output_path, index=False)
    print(f'Written {output_path} - {len(chunk)} rows')

print('Done splitting.')
