# For-Hire Vehicle Demand and Congestion Pricing

A dimensional warehouse for NYC trip and toll-zone data, built in MySQL 8.

CSCI 7435 Data Warehousing, Georgia Southern University, Fall 2026
Team 3: Yasmin Rocio Orduz Landazabal, Jairus McColumn II, Stephen Marullo

This repository builds the team3_dw warehouse and runs our OLAP queries using only SQL. The data is included, so there is nothing to download and no Python to install. One file builds and loads everything with no manual steps, and a rerun gives the same row counts and the same query results.

## 1. Final project files

| File | What it is |
| --- | --- |
| schema_load.sql | Builds and loads the warehouse on a clean MySQL 8 instance in one run |
| olap_queries.sql | The four prepared business-question queries, each labeled with its OLAP operations and C1-C4 steps |
| sql/performance_test.sql | Before-and-after EXPLAIN ANALYZE and timing for the agg_trip_daily summary table |
| results/load_output.txt | Our output from schema_load.sql on an empty MySQL 8.4 server |
| results/olap_output.txt | Our output from olap_queries.sql |
| results/performance_output.txt | Our output from sql/performance_test.sql |
| docs/Team3_Final_Slides.pdf | Final presentation slides |
| docs/Team3_Final_Project_Summary.pdf | One-page project summary with references |
| docs/Team3_Final_Literature_Evidence_Map.pdf | Literature evidence map |

schema_load.sql is the files in sql/ joined in run order. run_all.sql runs the same steps from the separate files.

## 2. Requirements

- MySQL Server 8 with the mysql command-line client. We tested with MySQL 8.4.13.
- A MySQL user that can create databases and run SET GLOBAL (for example root).
- About 1.1 GB for this repository and about 4 GB for the loaded database.

## 3. How to run

Open a terminal in the root folder of this repository and run:

    mysql -u root -p --local-infile=1 --table < schema_load.sql > load_output.txt

It has to be started from the root folder, because the load statements use relative paths. It took about five and a half minutes in our test on an empty database.

schema_load.sql runs these steps in order and stops at the first error. The step numbers match the ETL pipeline slide.

- Step 2 (sql/Team3_M2_DDL.sql): drops and recreates the team3_dw schema.
- Step 3 (sql/02_staging.sql): creates the team3_stg staging schema and loads the CSVs.
- Step 4 (sql/03_clean_reject.sql): applies the data quality rules. Rejected rows go to team3_stg.etl_reject with a reason code.
- Step 5 (sql/04_load_dimensions.sql): loads the dimensions (Unknown row first: key -1, or 19000101 in dim_date and 0 in dim_time so those keys keep their formats; SCD Type 2 on dim_service.cbd_fee_rate).
- Step 6 (sql/05_load_facts.sql): looks up the surrogate keys and loads fact_trip and fact_crz_entry.
- Step 7 (sql/06_verify.sql): runs the reconciliation, grain and orphan checks.
- Step 8 (sql/07_summary_table.sql): builds the agg_trip_daily summary table and checks its totals against fact_trip.

Then run the OLAP queries and the performance test:

    mysql -u root -p --table team3_dw < olap_queries.sql
    mysql -u root -p --table team3_dw < sql/performance_test.sql

olap_queries.sql also opens in MySQL Workbench, where each query can be run on its own.

## 4. Checking a run

Compare your output with results/load_output.txt. It shows the extract log, the reconciliation table (source rows + Unknown rows = loaded rows + rejected rows, for every table), one orphan check per fact foreign key, the row count for each data quality rule, row counts, sums and a row hash for both fact tables, and the summary table check. The grain checks print nothing when they pass.

The fact table check should read:

| table | rows | sum 1 | sum 2 | row hash |
| --- | --- | --- | --- | --- |
| fact_trip | 5701453 | 182835523.06 | 27072676.87 | 283472843 |
| fact_crz_entry | 1834704 | 87418663.00 | 11647510.00 | 1406122504 |

The summary table check should show 243677 rows in agg_trip_daily with the same trips, fare, fee and total as fact_trip.

results/verify_output.txt and results/query_output.txt are from Milestone 2 and are kept for reference.

## 5. The data

| Folder | Contents |
| --- | --- |
| data/trips | The 2% TLC trip sample, one CSV per original Parquet file (36 files) |
| data/mta | All 1,834,704 MTA Congestion Relief Zone entry rows, split into 5 parts |
| data/zones | TLC taxi zone lookup and the MTA CBD taxi zone crosswalk |
| data/ref | Two files we wrote: the congestion fee history and the federal holidays |
| data/extract_log.csv | Raw and sampled row counts for each source file |

The study window is January to June 2024 (before the toll) and January to June 2025 (after the toll started on January 5, 2025). Using the same months a year apart keeps seasonality out of the comparison.

These CSVs are the input to the warehouse. They still contain the bad rows, so the cleaning rules and reject logging run in step 4. The original files are about 6 GB, which is too large to keep here. They are published at:

- TLC trip records and taxi zone lookup: https://www.nyc.gov/site/tlc/about/tlc-trip-record-data.page
- MTA Congestion Relief Zone Vehicle Entries: https://data.ny.gov/d/t6yz-b64h
- MTA CBD taxi zones: https://data.ny.gov/d/yfdc-w5jh

The MTA revises its published data, so a new download can differ slightly from the copy kept here. The MTA data in this repository was downloaded on October 26, 2026.

## 6. How the sample was made

The CSVs in data were prepared once from the original files, and you do not need to repeat that to build the warehouse. The scripts that did it are in the ETL package we submitted for Milestone 2 (Team3_M2_ETL.zip): 00_download.py downloads the original files and 01_extract.py maps the three TLC layouts to one and takes the sample.

TLC trips are sampled at 2% for every service. The random generator for each file is seeded with 7435 plus a checksum of the file name, so the same rows are picked every time. Each trip keeps source_file and source_row_num, which point to its row in the original file. MTA rows are not sampled. To estimate full TLC volumes, multiply trip counts by 50. Percentages and ratios do not need scaling.

## 7. Common problems

- "Loading local data is disabled" or error 3948: make sure the command includes --local-infile=1 and that your user is allowed to run SET GLOBAL local_infile = 1.
- "Failed to open file" or "not found" for a file in data/: the command was not started from the root folder of this repository.
- "mysql" is not recognized: use the full path to the client, for example "C:\Program Files\MySQL\MySQL Server 8.4\bin\mysql.exe".
- MySQL Workbench cannot run LOAD DATA LOCAL from schema_load.sql without extra settings, so please use the command-line client for the build. Workbench is fine for olap_queries.sql.
