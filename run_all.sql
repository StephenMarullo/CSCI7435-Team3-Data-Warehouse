-- Team 3 warehouse rebuild. Run from the repository root (see README.md).
-- Step numbers match the ETL pipeline slide. Steps 0 and 1 were done once to prepare the CSVs in data/.

SET GLOBAL local_infile = 1;

-- Step 2: create the warehouse schema
source sql/Team3_M2_DDL.sql
-- Step 3: create the staging schema and load the CSVs
source sql/02_staging.sql
-- Step 4: apply the data quality rules and log rejects
source sql/03_clean_reject.sql
-- Step 5: load the dimensions
source sql/04_load_dimensions.sql
-- Step 6: look up surrogate keys and load the facts
source sql/05_load_facts.sql
-- Step 7: reconciliation, grain and orphan checks
source sql/06_verify.sql
-- Step 8: summary table for the heavy roll-ups, reconciled against fact_trip
source sql/07_summary_table.sql
