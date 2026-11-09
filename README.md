# For-Hire Vehicle Demand and Congestion Pricing

A dimensional warehouse for NYC trip and toll-zone data, built in MySQL 8.

CSCI 7435 Data Warehousing, Georgia Southern University, Fall 2026
Team 3: Yasmin Rocio Orduz Landazabal, Jairus McColumn II, Stephen Marullo

This repository rebuilds the team3_dw warehouse using only SQL. The data is included, so there is nothing to download and no Python to install. One command runs everything with no manual steps, and a rerun gives the same row counts and the same query results.

## 1. Requirements

- MySQL Server 8 with the mysql command-line client. We tested with MySQL 8.4.13.
- A MySQL user that can create databases and run SET GLOBAL (for example root).
- About 1.1 GB for this repository and about 4 GB for the loaded database.

## 2. How to run

Open a terminal in the root folder of this repository and run:

    mysql -u root -p --local-infile=1 --table -e "source run_all.sql" > results/my_verify_output.txt

It has to be started from the root folder, because the load statements use relative paths. It took about five minutes in our test on an empty database.

run_all.sql runs these steps in order and stops at the first error. The step numbers match the ETL pipeline slide.

- Step 2, sql/Team3_M2_DDL.sql: drops and recreates the team3_dw schema.
- Step 3, sql/02_staging.sql: creates the team3_stg staging schema and loads the CSVs.
- Step 4, sql/03_clean_reject.sql: applies the data quality rules. Rejected rows go to team3_stg.etl_reject with a reason code.
- Step 5, sql/04_load_dimensions.sql: loads the dimensions (Unknown row with key -1 first, SCD Type 2 on dim_service.cbd_fee_rate).
- Step 6, sql/05_load_facts.sql: looks up the surrogate keys and loads fact_trip and fact_crz_entry.
- Step 7, sql/06_verify.sql: runs the reconciliation, grain and orphan checks.

To run the OLAP queries afterward:

    mysql -u root -p --table team3_dw -e "source sql/Team3_M2_Queries.sql"

## 3. Checking a run

Compare your output with results/verify_output.txt, which is from our own run of this repository. It shows the extract log, the reconciliation table (source rows + Unknown rows = loaded rows + rejected rows, for every table), one orphan check per fact foreign key, the row count for each data quality rule, and row counts, sums and a row hash for both fact tables. The grain checks print nothing when they pass.

The last table should read:

| table | rows | sum 1 | sum 2 | row hash |
| --- | --- | --- | --- | --- |
| fact_trip | 5701453 | 182835523.06 | 27072676.87 | 283472843 |
| fact_crz_entry | 1834704 | 87418663.00 | 11647510.00 | 1406122504 |

results/query_output.txt has the output of the OLAP queries.

## 4. The data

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

## 5. How the sample was made

The CSVs in data were prepared once from the original files, and you do not need to repeat that to build the warehouse. The scripts that did it are in the ETL package we submitted (Team3_M2_ETL.zip): 00_download.py downloads the original files and 01_extract.py maps the three TLC layouts to one and takes the sample.

TLC trips are sampled at 2% for every service. The random generator for each file is seeded with 7435 plus a checksum of the file name, so the same rows are picked every time. Each trip keeps source_file and source_row_num, which point to its row in the original file. MTA rows are not sampled. To estimate full TLC volumes, multiply trip counts by 50. Percentages and ratios do not need scaling.

## 6. Common problems

- "Loading local data is disabled" or error 3948: make sure the command includes --local-infile=1 and that your user is allowed to run SET GLOBAL local_infile = 1.
- "Failed to open file" or "not found" for a file in sql/ or data/: the command was not started from the root folder of this repository.
- "mysql" is not recognized: use the full path to the client, for example "C:\Program Files\MySQL\MySQL Server 8.4\bin\mysql.exe".
- MySQL Workbench does not run the source command, so please use the command-line client.
