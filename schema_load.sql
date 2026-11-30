-- Team 3, CSCI 7435 Final Project: schema_load.sql
-- For-Hire Vehicle Demand and Congestion Pricing
--
-- Builds and loads the team3_dw warehouse on a clean MySQL 8 instance in one run.
-- It creates the warehouse schema, stages the CSVs in data/, applies the data
-- quality rules, loads the dimensions and facts, verifies the load, and builds
-- the agg_trip_daily summary table.
--
-- How to run (from the repository root, so the data/ paths resolve):
--   mysql -u root -p --local-infile=1 --table < schema_load.sql > load_output.txt
-- The server must allow LOCAL INFILE; the next line turns it on (needs an admin user).
-- A full run takes about 6 minutes. It drops and recreates team3_stg and team3_dw,
-- so it can be rerun. The verification output should match results/verify_output.txt.
--
-- Sections:
--   Step 2  Warehouse schema (dimensions, facts, keys, indexes)
--   Step 3  Staging schema and CSV load
--   Step 4  Data quality rules and reject log
--   Step 5  Dimension load (Unknown row first, SCD Type 2 on the fee rate)
--   Step 6  Surrogate key lookup and fact load
--   Step 7  Load verification (row counts source -> staging -> warehouse, grain, orphans)
--   Step 8  Summary table agg_trip_daily, reconciled against fact_trip
-- Steps 0 and 1 (download and 2% sample) were done once in Python; their output is data/.

SET GLOBAL local_infile = 1;


-- =============================================================================
-- STEP 2: WAREHOUSE SCHEMA   (sql/Team3_M2_DDL.sql)
-- =============================================================================
-- Team 3, CSCI 7435: warehouse schema for MySQL 8 (Milestone 2 design, revised for the Final Project)
-- For-Hire Vehicle Demand and Congestion Pricing
-- Constellation schema: fact_trip and fact_crz_entry share dim_date and dim_time.
-- Every dimension has an Unknown row, so fact foreign keys are never NULL. Its key keeps the
-- format of each key: -1 for the integer surrogate keys, 19000101 for date_key (yyyymmdd)
-- and 0 for time_key (buckets 1..144).
-- The script drops and recreates team3_dw, so it can be rerun.


DROP DATABASE IF EXISTS team3_dw;
CREATE DATABASE team3_dw CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE team3_dw;

-- dim_date  (conformed)  Hierarchy: day -> month -> quarter -> year
-- week_of_year is an alternate grouping (weeks do not roll up into months); it is not a hierarchy level.
-- Built from a calendar range, not from fact dates (see sql/04_load_dimensions.sql).
-- date_key is a yyyymmdd integer generated in the warehouse.
CREATE TABLE dim_date (
    date_key        INT          NOT NULL,              -- surrogate (yyyymmdd); 19000101 = Unknown
    full_date       DATE         NULL,                  -- natural key (NULL only for Unknown)
    day_of_month    TINYINT      NOT NULL,
    day_of_week     TINYINT      NOT NULL,              -- 1 = Monday ... 7 = Sunday; 0 = Unknown
    day_name        VARCHAR(9)   NOT NULL,
    is_weekend      BOOLEAN      NOT NULL,
    is_holiday      BOOLEAN      NOT NULL,
    holiday_name    VARCHAR(40)  NULL,
    week_of_year    TINYINT      NOT NULL,              -- ISO week
    month_num       TINYINT      NOT NULL,
    month_name      VARCHAR(9)   NOT NULL,
    month_label     CHAR(7)      NOT NULL,              -- '2025-01'  (month level, unique across years)
    quarter_num     TINYINT      NOT NULL,
    quarter_label   CHAR(7)      NOT NULL,              -- '2025-Q1'  (quarter level, unique across years)
    year_num        SMALLINT     NOT NULL,
    toll_phase      VARCHAR(10)  NOT NULL,              -- fee schedule in force: 'Pre-toll' before 2025-01-05,
                                                        -- 'Post-toll' from then on; 'Unknown'. Not CRZ peak/off-peak,
                                                        -- which needs date and time together.
    PRIMARY KEY (date_key),
    UNIQUE KEY uq_dim_date_full_date (full_date),
    KEY ix_dim_date_month (month_label),                 -- roll-up / drill-down along the hierarchy
    KEY ix_dim_date_quarter (quarter_label),
    KEY ix_dim_date_toll_phase (toll_phase)             -- slice on pre/post toll phase
) ENGINE=InnoDB;

-- dim_time  (conformed)  Hierarchy: 10-minute bucket -> hour -> day part
-- 144 buckets per day; matches the MTA 10-minute block grain.
CREATE TABLE dim_time (
    time_key        SMALLINT     NOT NULL,              -- surrogate 1..144; 0 = Unknown
    bucket_start    TIME         NULL,                  -- natural key, e.g. 08:10:00
    bucket_label    CHAR(5)      NOT NULL,              -- '08:10'
    hour_of_day     TINYINT      NOT NULL,              -- 0..23 (99 = Unknown)
    hour_label      CHAR(11)     NOT NULL,              -- '08:00-08:59'
    day_part        VARCHAR(10)  NOT NULL,              -- Overnight / AM Peak / Midday / PM Peak / Evening
    PRIMARY KEY (time_key),
    UNIQUE KEY uq_dim_time_bucket (bucket_start),
    KEY ix_dim_time_day_part (day_part)                 -- dice on PM Peak etc.
) ENGINE=InnoDB;

-- dim_zone  (role-played as pickup zone and dropoff zone)
-- Hierarchy: zone -> borough.  service_zone is an alternate grouping, not a hierarchy level.
-- in_crz comes from the MTA CBD taxi-zone crosswalk
-- and is the bridge between TLC geography and the MTA Congestion Relief Zone.
-- SCD: Type 1 (label corrections overwrite).
CREATE TABLE dim_zone (
    zone_key        INT          NOT NULL AUTO_INCREMENT,
    location_id     SMALLINT     NOT NULL,              -- natural key: TLC LocationID (1..265); -1 = Unknown
    zone_name       VARCHAR(60)  NOT NULL,
    borough         VARCHAR(20)  NOT NULL,
    service_zone    VARCHAR(20)  NOT NULL,              -- Yellow Zone / Boro Zone / Airports / EWR
    in_crz          BOOLEAN      NOT NULL,
    crz_label       VARCHAR(12)  NOT NULL,              -- 'Inside CRZ' / 'Outside CRZ' / 'Unknown'
    PRIMARY KEY (zone_key),
    UNIQUE KEY uq_dim_zone_location (location_id),
    KEY ix_dim_zone_borough (borough),                  -- roll-up zone -> borough
    KEY ix_dim_zone_in_crz (in_crz)                     -- filter trips into the CRZ
) ENGINE=InnoDB;

-- dim_service  Hierarchy: service_code -> service_type -> service_category
-- provider_name is a descriptive attribute, not a level: a provider can run more than one
-- service, so it would not roll up to a single parent.
-- SCD Type 2 on cbd_fee_rate (per-trip congestion fee schedule).
-- Natural key + effective_date identifies a version.
CREATE TABLE dim_service (
    service_key      INT          NOT NULL AUTO_INCREMENT,
    service_code     VARCHAR(10)  NOT NULL,             -- natural key: YELLOW, GREEN, HV0003, HV0005; 'UNKNOWN'
    provider_name    VARCHAR(30)  NOT NULL,             -- attribute: Yellow Taxi / Green Taxi / Uber / Lyft (Type 1)
    service_type     VARCHAR(20)  NOT NULL,             -- Yellow Taxi / Green Taxi / High-Volume FHV (Type 1)
    service_category VARCHAR(20)  NOT NULL,             -- Taxi / For-Hire Vehicle
    cbd_fee_rate     DECIMAL(5,2) NOT NULL,             -- Type 2 tracked attribute
    effective_date   DATE         NOT NULL,
    end_date         DATE         NOT NULL,             -- 9999-12-31 for the current row
    is_current       BOOLEAN      NOT NULL,
    PRIMARY KEY (service_key),
    UNIQUE KEY uq_dim_service_version (service_code, effective_date),
    KEY ix_dim_service_lookup (service_code, effective_date, end_date)   -- SK lookup during fact load
) ENGINE=InnoDB;

-- dim_payment  Hierarchy: payment type -> payment group
CREATE TABLE dim_payment (
    payment_key       INT          NOT NULL AUTO_INCREMENT,
    payment_type_code SMALLINT     NOT NULL,            -- natural key: TLC payment_type 0..6; 99 = HVFHS (not reported); -1 = Unknown
    payment_desc      VARCHAR(40)  NOT NULL,
    payment_group     VARCHAR(20)  NOT NULL,            -- Card / Cash / Non-revenue / Not reported / Unknown
    PRIMARY KEY (payment_key),
    UNIQUE KEY uq_dim_payment_code (payment_type_code)
) ENGINE=InnoDB;

-- dim_rate_code
CREATE TABLE dim_rate_code (
    rate_key        INT          NOT NULL AUTO_INCREMENT,
    ratecode_id     SMALLINT     NOT NULL,              -- natural key: TLC RatecodeID 1..6, 99; 900 = N/A (HVFHS); -1 = Unknown
    rate_desc       VARCHAR(40)  NOT NULL,
    is_airport_rate BOOLEAN      NOT NULL,
    PRIMARY KEY (rate_key),
    UNIQUE KEY uq_dim_rate_code (ratecode_id)
) ENGINE=InnoDB;

-- dim_crossing  (MTA detection group)  Hierarchy: crossing -> region
CREATE TABLE dim_crossing (
    crossing_key     INT          NOT NULL AUTO_INCREMENT,
    detection_group  VARCHAR(60)  NOT NULL,             -- natural key, e.g. 'Brooklyn Bridge'
    detection_region VARCHAR(40)  NOT NULL,             -- e.g. 'Brooklyn', 'FDR Drive'
    PRIMARY KEY (crossing_key),
    UNIQUE KEY uq_dim_crossing_group (detection_group)
) ENGINE=InnoDB;

-- dim_vehicle_class  (MTA)  Hierarchy: vehicle class -> class group
CREATE TABLE dim_vehicle_class (
    vehicle_class_key INT          NOT NULL AUTO_INCREMENT,
    vehicle_class     VARCHAR(60)  NOT NULL,            -- natural key, e.g. 'TLC Taxi/FHV'
    class_group       VARCHAR(20)  NOT NULL,            -- Passenger / Commercial / TLC / Unknown
    PRIMARY KEY (vehicle_class_key),
    UNIQUE KEY uq_dim_vehicle_class (vehicle_class)
) ENGINE=InnoDB;

-- FACT TABLES

-- fact_trip  Grain: one row per completed TLC trip, captured at pickup.
-- Dropoff has no separate key: trip_duration_sec keeps the duration, so dropoff time = pickup + duration.
-- Degenerate dimension (source_file, source_row_num) identifies the trip,
-- because TLC publishes no trip ID; its UNIQUE key enforces the grain.
-- Only additive base measures are stored; fare per mile etc. are computed
-- at query time.
CREATE TABLE fact_trip (
    trip_key              BIGINT        NOT NULL AUTO_INCREMENT,
    pickup_date_key       INT           NOT NULL,
    pickup_time_key       SMALLINT      NOT NULL,
    pu_zone_key           INT           NOT NULL,
    do_zone_key           INT           NOT NULL,
    service_key           INT           NOT NULL,
    payment_key           INT           NOT NULL,
    rate_key              INT           NOT NULL,
    -- degenerate dimensions
    source_file           VARCHAR(40)   NOT NULL,
    source_row_num        INT UNSIGNED  NOT NULL,
    -- measures (all additive)
    trip_count            TINYINT       NOT NULL DEFAULT 1,
    passenger_count       SMALLINT      NULL,
    trip_distance_mi      DECIMAL(9,2)  NOT NULL,
    trip_duration_sec     INT           NOT NULL,
    fare_amount           DECIMAL(10,2) NOT NULL,
    tip_amount            DECIMAL(10,2) NOT NULL,
    tolls_amount          DECIMAL(10,2) NOT NULL,
    congestion_surcharge  DECIMAL(10,2) NOT NULL,
    airport_fee           DECIMAL(10,2) NOT NULL,
    cbd_congestion_fee    DECIMAL(10,2) NOT NULL,
    other_surcharges      DECIMAL(10,2) NOT NULL,
    total_amount          DECIMAL(10,2) NOT NULL,
    PRIMARY KEY (trip_key),
    UNIQUE KEY uq_fact_trip_grain (source_file, source_row_num),
    -- Composite indexes, leading with date because every business question filters on time:
    KEY ix_fact_trip_date_do   (pickup_date_key, do_zone_key),   -- BQ1/BQ5: trips ending in the CRZ by date
    KEY ix_fact_trip_date_pu   (pickup_date_key, pu_zone_key),   -- BQ2: revenue by pickup borough
    KEY ix_fact_trip_svc_date  (service_key, pickup_date_key),   -- BQ3/BQ4: mode mix by service over time
    KEY ix_fact_trip_time      (pickup_time_key),                -- BQ4: day-part dice
    KEY ix_fact_trip_payment   (payment_key),                    -- FK support
    KEY ix_fact_trip_rate      (rate_key),                       -- FK support
    CONSTRAINT fk_trip_date    FOREIGN KEY (pickup_date_key) REFERENCES dim_date (date_key),
    CONSTRAINT fk_trip_time    FOREIGN KEY (pickup_time_key) REFERENCES dim_time (time_key),
    CONSTRAINT fk_trip_pu_zone FOREIGN KEY (pu_zone_key)     REFERENCES dim_zone (zone_key),
    CONSTRAINT fk_trip_do_zone FOREIGN KEY (do_zone_key)     REFERENCES dim_zone (zone_key),
    CONSTRAINT fk_trip_service FOREIGN KEY (service_key)     REFERENCES dim_service (service_key),
    CONSTRAINT fk_trip_payment FOREIGN KEY (payment_key)     REFERENCES dim_payment (payment_key),
    CONSTRAINT fk_trip_rate    FOREIGN KEY (rate_key)        REFERENCES dim_rate_code (rate_key)
) ENGINE=InnoDB;

-- fact_crz_entry  Grain: one row per 10-minute block x detection group x vehicle class.
-- The composite primary key IS the grain, so a duplicate grain cannot be stored.
CREATE TABLE fact_crz_entry (
    date_key                 INT       NOT NULL,
    time_key                 SMALLINT  NOT NULL,
    crossing_key             INT       NOT NULL,
    vehicle_class_key        INT       NOT NULL,
    crz_entries              INT       NOT NULL,     -- additive
    excluded_roadway_entries INT       NOT NULL,     -- additive (separate count, not a subset of crz_entries)
    PRIMARY KEY (date_key, time_key, crossing_key, vehicle_class_key),
    KEY ix_crz_class_date   (vehicle_class_key, date_key),   -- BQ5: TLC Taxi/FHV class by day
    KEY ix_crz_crossing     (crossing_key),                   -- FK support / slice by crossing
    KEY ix_crz_time         (time_key),                       -- FK support / day-part dice
    CONSTRAINT fk_crz_date     FOREIGN KEY (date_key)          REFERENCES dim_date (date_key),
    CONSTRAINT fk_crz_time     FOREIGN KEY (time_key)          REFERENCES dim_time (time_key),
    CONSTRAINT fk_crz_crossing FOREIGN KEY (crossing_key)      REFERENCES dim_crossing (crossing_key),
    CONSTRAINT fk_crz_class    FOREIGN KEY (vehicle_class_key) REFERENCES dim_vehicle_class (vehicle_class_key)
) ENGINE=InnoDB;


-- =============================================================================
-- STEP 3: STAGING SCHEMA AND CSV LOAD   (sql/02_staging.sql)
-- =============================================================================
-- Step 3: staging schema team3_stg (OLAP queries never use it).
-- Loads the CSVs in the data folder. The paths are relative to the repository root, so run this file from the repository root.
DROP DATABASE IF EXISTS team3_stg;
CREATE DATABASE team3_stg CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE team3_stg;

CREATE TABLE stg_trip (
    service_code         VARCHAR(10)   NULL,
    source_file          VARCHAR(40)   NOT NULL,
    source_row_num       INT UNSIGNED  NOT NULL,
    file_month           CHAR(7)       NOT NULL,
    pickup_dt            DATETIME      NULL,
    dropoff_dt           DATETIME      NULL,
    pu_location_id       SMALLINT      NULL,
    do_location_id       SMALLINT      NULL,
    passenger_count      SMALLINT      NULL,
    ratecode_id          SMALLINT      NULL,
    payment_type         SMALLINT      NULL,
    trip_distance        DECIMAL(12,2) NULL,
    trip_duration_sec    INT           NULL,
    fare_amount          DECIMAL(12,2) NULL,
    tip_amount           DECIMAL(12,2) NULL,
    tolls_amount         DECIMAL(12,2) NULL,
    congestion_surcharge DECIMAL(12,2) NULL,
    airport_fee          DECIMAL(12,2) NULL,
    cbd_congestion_fee   DECIMAL(12,2) NULL,
    other_surcharges     DECIMAL(12,2) NULL,
    total_amount         DECIMAL(12,2) NULL,
    PRIMARY KEY (source_file, source_row_num)
) ENGINE=InnoDB;

CREATE TABLE stg_mta (
    source_file              VARCHAR(80)  NOT NULL,
    source_row_num           INT UNSIGNED NOT NULL,
    toll_date                DATE         NULL,
    block_start              TIME         NULL,
    vehicle_class            VARCHAR(60)  NULL,
    detection_group          VARCHAR(60)  NULL,
    detection_region         VARCHAR(40)  NULL,
    crz_entries              INT          NULL,
    excluded_roadway_entries INT          NULL,
    PRIMARY KEY (source_file, source_row_num)
) ENGINE=InnoDB;

CREATE TABLE stg_zone (
    location_id  SMALLINT    NULL,
    borough      VARCHAR(20) NULL,
    zone_name    VARCHAR(60) NULL,
    service_zone VARCHAR(20) NULL
) ENGINE=InnoDB;

CREATE TABLE stg_crz_zone (
    location_id SMALLINT NOT NULL PRIMARY KEY
) ENGINE=InnoDB;

CREATE TABLE stg_fee_schedule (
    service_code     VARCHAR(10)  NOT NULL,
    provider_name    VARCHAR(30)  NOT NULL,
    service_type     VARCHAR(20)  NOT NULL,
    service_category VARCHAR(20)  NOT NULL,
    cbd_fee_rate     DECIMAL(5,2) NOT NULL,
    effective_date   DATE         NOT NULL,
    source_note      VARCHAR(120) NULL,
    PRIMARY KEY (service_code, effective_date)
) ENGINE=InnoDB;

CREATE TABLE stg_holiday (
    holiday_date DATE        NOT NULL PRIMARY KEY,
    holiday_name VARCHAR(40) NOT NULL
) ENGINE=InnoDB;

CREATE TABLE extract_log (
    source_file VARCHAR(80)  NOT NULL PRIMARY KEY,
    source_kind VARCHAR(30)  NOT NULL,
    raw_rows    BIGINT       NOT NULL,
    staged_rows BIGINT       NOT NULL,
    notes       VARCHAR(255) NULL
) ENGINE=InnoDB;

-- Rejected rows, one per source row, with a reason code. Nothing is dropped silently.
CREATE TABLE etl_reject (
    reject_id      BIGINT       NOT NULL AUTO_INCREMENT PRIMARY KEY,
    target_table   VARCHAR(30)  NOT NULL,      -- warehouse table the row was meant for
    source_file    VARCHAR(80)  NOT NULL,
    source_row_num INT UNSIGNED NOT NULL,
    reason_code    VARCHAR(20)  NOT NULL,
    reason_detail  VARCHAR(200) NULL,
    UNIQUE KEY uq_reject_row (target_table, source_file, source_row_num),
    KEY ix_reject_reason (target_table, reason_code)
) ENGINE=InnoDB;

-- Row counts for every data-quality rule (feeds the data quality slide and the load output).
CREATE TABLE etl_dq_log (
    rule_order     TINYINT      NOT NULL PRIMARY KEY,
    issue_category VARCHAR(30)  NOT NULL,      -- Missing / Erroneous / Misleading / Format conflict / Semantic conflict
    rule_code      VARCHAR(20)  NOT NULL,
    rule_text      VARCHAR(255) NOT NULL,
    action_taken   VARCHAR(40)  NOT NULL,      -- Rejected / Kept as NULL / Defaulted to 0 / Mapped to member / Kept, documented
    rows_affected  BIGINT       NOT NULL
) ENGINE=InnoDB;

LOAD DATA LOCAL INFILE 'data/trips/yellow_tripdata_2024-01.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/yellow_tripdata_2024-02.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/yellow_tripdata_2024-03.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/yellow_tripdata_2024-04.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/yellow_tripdata_2024-05.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/yellow_tripdata_2024-06.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/yellow_tripdata_2025-01.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/yellow_tripdata_2025-02.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/yellow_tripdata_2025-03.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/yellow_tripdata_2025-04.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/yellow_tripdata_2025-05.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/yellow_tripdata_2025-06.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/green_tripdata_2024-01.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/green_tripdata_2024-02.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/green_tripdata_2024-03.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/green_tripdata_2024-04.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/green_tripdata_2024-05.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/green_tripdata_2024-06.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/green_tripdata_2025-01.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/green_tripdata_2025-02.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/green_tripdata_2025-03.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/green_tripdata_2025-04.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/green_tripdata_2025-05.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/green_tripdata_2025-06.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/fhvhv_tripdata_2024-01.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/fhvhv_tripdata_2024-02.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/fhvhv_tripdata_2024-03.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/fhvhv_tripdata_2024-04.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/fhvhv_tripdata_2024-05.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/fhvhv_tripdata_2024-06.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/fhvhv_tripdata_2025-01.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/fhvhv_tripdata_2025-02.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/fhvhv_tripdata_2025-03.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/fhvhv_tripdata_2025-04.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/fhvhv_tripdata_2025-05.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/trips/fhvhv_tripdata_2025-06.csv' INTO TABLE stg_trip
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/mta/mta_part01.csv' INTO TABLE stg_mta
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/mta/mta_part02.csv' INTO TABLE stg_mta
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/mta/mta_part03.csv' INTO TABLE stg_mta
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/mta/mta_part04.csv' INTO TABLE stg_mta
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/mta/mta_part05.csv' INTO TABLE stg_mta
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/zones/stg_zone.csv' INTO TABLE stg_zone
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/zones/stg_crz_zone.csv' INTO TABLE stg_crz_zone
    FIELDS TERMINATED BY ',' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/extract_log.csv' INTO TABLE extract_log
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n';
LOAD DATA LOCAL INFILE 'data/ref/cbd_fee_schedule.csv' INTO TABLE stg_fee_schedule
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n' IGNORE 1 LINES;
LOAD DATA LOCAL INFILE 'data/ref/us_federal_holidays.csv' INTO TABLE stg_holiday
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' LINES TERMINATED BY '\n' IGNORE 1 LINES;

-- Indexes for the cleaning and surrogate-key lookups that follow
CREATE INDEX ix_stg_trip_dup ON stg_trip (service_code, pickup_dt, dropoff_dt, pu_location_id, do_location_id);
CREATE INDEX ix_stg_mta_grain ON stg_mta (toll_date, block_start, detection_group, vehicle_class);


-- =============================================================================
-- STEP 4: DATA QUALITY RULES AND REJECT LOG   (sql/03_clean_reject.sql)
-- =============================================================================
-- Step 4: data quality rules, run on staging before any warehouse load.
-- Rules run in order and a row is rejected for the first rule it fails, so each reject has one reason.
-- Rejected rows go to team3_stg.etl_reject. Rows kept but repaired are counted in team3_stg.etl_dq_log.
-- Categories follow Rahm and Do (2000): missing, erroneous, misleading, format and semantic conflicts.
USE team3_stg;

-- TLC trips -> fact_trip

-- T1 Missing pickup or dropoff timestamp (cannot place the trip in time)
INSERT INTO etl_reject (target_table, source_file, source_row_num, reason_code, reason_detail)
SELECT 'fact_trip', s.source_file, s.source_row_num, 'MISSING_TS', 'pickup or dropoff timestamp is NULL'
FROM stg_trip AS s
WHERE (s.pickup_dt IS NULL OR s.dropoff_dt IS NULL)
ORDER BY s.source_file, s.source_row_num;

-- T2 Pickup date outside the month of the file it came from (meter clock error)
INSERT INTO etl_reject (target_table, source_file, source_row_num, reason_code, reason_detail)
SELECT 'fact_trip', s.source_file, s.source_row_num, 'OUT_OF_MONTH',
       CONCAT('pickup ', s.pickup_dt, ' not in file month ', s.file_month)
FROM stg_trip AS s
WHERE DATE_FORMAT(s.pickup_dt, '%Y-%m') <> s.file_month
  AND NOT EXISTS (SELECT 1 FROM etl_reject r WHERE r.target_table = 'fact_trip'
                  AND r.source_file = s.source_file AND r.source_row_num = s.source_row_num)
ORDER BY s.source_file, s.source_row_num;

-- T3 Exact duplicate trip (same service, times, zones, distance, total); keep the first occurrence
INSERT INTO etl_reject (target_table, source_file, source_row_num, reason_code, reason_detail)
SELECT 'fact_trip', d.source_file, d.source_row_num, 'DUPLICATE', 'exact duplicate of an earlier trip row'
FROM (
    SELECT s.source_file, s.source_row_num,
           ROW_NUMBER() OVER (PARTITION BY s.service_code, s.pickup_dt, s.dropoff_dt, s.pu_location_id,
                                           s.do_location_id, s.trip_distance, s.total_amount
                              ORDER BY s.source_file, s.source_row_num) AS rn
    FROM stg_trip AS s
) AS d
WHERE d.rn > 1
  AND NOT EXISTS (SELECT 1 FROM etl_reject r WHERE r.target_table = 'fact_trip'
                  AND r.source_file = d.source_file AND r.source_row_num = d.source_row_num)
ORDER BY d.source_file, d.source_row_num;

-- T4 Impossible duration: dropoff not after pickup, or longer than 24 hours
INSERT INTO etl_reject (target_table, source_file, source_row_num, reason_code, reason_detail)
SELECT 'fact_trip', s.source_file, s.source_row_num, 'BAD_DURATION',
       CONCAT('duration ', s.trip_duration_sec, ' s')
FROM stg_trip AS s
WHERE (s.trip_duration_sec IS NULL OR s.trip_duration_sec <= 0 OR s.trip_duration_sec > 86400)
  AND NOT EXISTS (SELECT 1 FROM etl_reject r WHERE r.target_table = 'fact_trip'
                  AND r.source_file = s.source_file AND r.source_row_num = s.source_row_num)
ORDER BY s.source_file, s.source_row_num;

-- T5 Misleading negative money: negative fare, total, or congestion fee (voids/refund corrections,
--    not completed trips; Milestone 1 found cbd_congestion_fee = -0.75)
INSERT INTO etl_reject (target_table, source_file, source_row_num, reason_code, reason_detail)
SELECT 'fact_trip', s.source_file, s.source_row_num, 'NEGATIVE_AMOUNT',
       CONCAT('fare ', s.fare_amount, ', total ', s.total_amount, ', cbd fee ', COALESCE(s.cbd_congestion_fee, 0))
FROM stg_trip AS s
WHERE (s.fare_amount < 0 OR s.total_amount < 0 OR s.cbd_congestion_fee < 0)
  AND NOT EXISTS (SELECT 1 FROM etl_reject r WHERE r.target_table = 'fact_trip'
                  AND r.source_file = s.source_file AND r.source_row_num = s.source_row_num)
ORDER BY s.source_file, s.source_row_num;

-- T6 Missing or negative distance
INSERT INTO etl_reject (target_table, source_file, source_row_num, reason_code, reason_detail)
SELECT 'fact_trip', s.source_file, s.source_row_num, 'BAD_DISTANCE', 'trip distance NULL or negative'
FROM stg_trip AS s
WHERE (s.trip_distance IS NULL OR s.trip_distance < 0)
  AND NOT EXISTS (SELECT 1 FROM etl_reject r WHERE r.target_table = 'fact_trip'
                  AND r.source_file = s.source_file AND r.source_row_num = s.source_row_num)
ORDER BY s.source_file, s.source_row_num;

-- T7 Erroneous distance: more than 200 miles (beyond any plausible NYC-area taxi trip)
--    Written for the Milestone 1 record of 77,463.55 miles billed at $22.75 (in the full June 2025 green file, not in the 2% sample).
INSERT INTO etl_reject (target_table, source_file, source_row_num, reason_code, reason_detail)
SELECT 'fact_trip', s.source_file, s.source_row_num, 'DISTANCE_MAX',
       CONCAT(s.trip_distance, ' mi for $', s.total_amount)
FROM stg_trip AS s
WHERE s.trip_distance > 200
  AND NOT EXISTS (SELECT 1 FROM etl_reject r WHERE r.target_table = 'fact_trip'
                  AND r.source_file = s.source_file AND r.source_row_num = s.source_row_num)
ORDER BY s.source_file, s.source_row_num;

-- T8 Correlated-measure check (Kuo, Li & Kifer, 2018): distance and duration must agree.
--    Implied average speed above 80 mph is a meter/GPS error, not a real trip.
INSERT INTO etl_reject (target_table, source_file, source_row_num, reason_code, reason_detail)
SELECT 'fact_trip', s.source_file, s.source_row_num, 'IMPLIED_SPEED',
       CONCAT(ROUND(s.trip_distance * 3600 / s.trip_duration_sec, 1), ' mph implied')
FROM stg_trip AS s
WHERE s.trip_distance > 0 AND s.trip_duration_sec > 0
  AND s.trip_distance * 3600 / s.trip_duration_sec > 80
  AND NOT EXISTS (SELECT 1 FROM etl_reject r WHERE r.target_table = 'fact_trip'
                  AND r.source_file = s.source_file AND r.source_row_num = s.source_row_num)
ORDER BY s.source_file, s.source_row_num;

-- MTA entries -> fact_crz_entry

-- M1 Missing date or 10-minute block
INSERT INTO etl_reject (target_table, source_file, source_row_num, reason_code, reason_detail)
SELECT 'fact_crz_entry', m.source_file, m.source_row_num, 'MISSING_TS', 'toll date or 10-minute block is NULL'
FROM stg_mta AS m
WHERE m.toll_date IS NULL OR m.block_start IS NULL
ORDER BY m.source_file, m.source_row_num;

-- M2 Outside the study window
INSERT INTO etl_reject (target_table, source_file, source_row_num, reason_code, reason_detail)
SELECT 'fact_crz_entry', m.source_file, m.source_row_num, 'OUT_OF_WINDOW', CONCAT('toll date ', m.toll_date)
FROM stg_mta AS m
WHERE (m.toll_date < DATE('2025-01-05') OR m.toll_date > DATE('2025-06-30'))
  AND NOT EXISTS (SELECT 1 FROM etl_reject r WHERE r.target_table = 'fact_crz_entry'
                  AND r.source_file = m.source_file AND r.source_row_num = m.source_row_num)
ORDER BY m.source_file, m.source_row_num;

-- M3 Missing or negative counts
INSERT INTO etl_reject (target_table, source_file, source_row_num, reason_code, reason_detail)
SELECT 'fact_crz_entry', m.source_file, m.source_row_num, 'BAD_COUNT',
       CONCAT('crz ', COALESCE(m.crz_entries, 'NULL'), ', excluded ', COALESCE(m.excluded_roadway_entries, 'NULL'))
FROM stg_mta AS m
WHERE (m.crz_entries IS NULL OR m.excluded_roadway_entries IS NULL
       OR m.crz_entries < 0 OR m.excluded_roadway_entries < 0)
  AND NOT EXISTS (SELECT 1 FROM etl_reject r WHERE r.target_table = 'fact_crz_entry'
                  AND r.source_file = m.source_file AND r.source_row_num = m.source_row_num)
ORDER BY m.source_file, m.source_row_num;

-- M4 Duplicate grain (same date, block, crossing, vehicle class); keep the first row
INSERT INTO etl_reject (target_table, source_file, source_row_num, reason_code, reason_detail)
SELECT 'fact_crz_entry', d.source_file, d.source_row_num, 'DUPLICATE', 'duplicate grain row'
FROM (
    SELECT m.source_file, m.source_row_num,
           ROW_NUMBER() OVER (PARTITION BY m.toll_date, m.block_start, m.detection_group, m.vehicle_class
                              ORDER BY m.source_file, m.source_row_num) AS rn
    FROM stg_mta AS m
    WHERE NOT EXISTS (SELECT 1 FROM etl_reject r WHERE r.target_table = 'fact_crz_entry'
                      AND r.source_file = m.source_file AND r.source_row_num = m.source_row_num)
) AS d
WHERE d.rn > 1
ORDER BY d.source_file, d.source_row_num;

-- Clean views
CREATE OR REPLACE VIEW v_trip_clean AS
SELECT s.* FROM stg_trip AS s
WHERE NOT EXISTS (SELECT 1 FROM etl_reject r WHERE r.target_table = 'fact_trip'
                  AND r.source_file = s.source_file AND r.source_row_num = s.source_row_num);

CREATE OR REPLACE VIEW v_mta_clean AS
SELECT m.* FROM stg_mta AS m
WHERE NOT EXISTS (SELECT 1 FROM etl_reject r WHERE r.target_table = 'fact_crz_entry'
                  AND r.source_file = m.source_file AND r.source_row_num = m.source_row_num);

-- Data-quality log
INSERT INTO etl_dq_log
SELECT 1, 'Missing', 'MISSING_TS', 'TLC pickup or dropoff timestamp is NULL', 'Rejected',
       (SELECT COUNT(*) FROM etl_reject WHERE target_table = 'fact_trip' AND reason_code = 'MISSING_TS')
UNION ALL
SELECT 2, 'Missing', 'EHAIL_FEE_EMPTY', 'Green ehail_fee is 100% NULL; column not carried, treated as 0 in other_surcharges',
       'Defaulted to 0',
       (SELECT COUNT(*) FROM stg_trip WHERE service_code = 'GREEN')
UNION ALL
SELECT 3, 'Missing', 'NULL_PASSENGERS', 'Taxi passenger_count is NULL', 'Kept as NULL',
       (SELECT COUNT(*) FROM v_trip_clean WHERE passenger_count IS NULL AND service_code IN ('YELLOW', 'GREEN'))
UNION ALL
SELECT 4, 'Missing', 'NULL_SURCHARGE', 'congestion_surcharge or airport_fee NULL (green files have no airport_fee column)', 'Defaulted to 0',
       (SELECT COUNT(*) FROM v_trip_clean WHERE congestion_surcharge IS NULL OR airport_fee IS NULL)
UNION ALL
SELECT 6, 'Erroneous', 'OUT_OF_MONTH', 'TLC pickup date outside the file month', 'Rejected',
       (SELECT COUNT(*) FROM etl_reject WHERE target_table = 'fact_trip' AND reason_code = 'OUT_OF_MONTH')
UNION ALL
SELECT 7, 'Erroneous', 'DUPLICATE', 'Exact duplicate TLC trip row', 'Rejected',
       (SELECT COUNT(*) FROM etl_reject WHERE target_table = 'fact_trip' AND reason_code = 'DUPLICATE')
UNION ALL
SELECT 8, 'Erroneous', 'BAD_DURATION', 'Dropoff not after pickup, or trip longer than 24 h', 'Rejected',
       (SELECT COUNT(*) FROM etl_reject WHERE target_table = 'fact_trip' AND reason_code = 'BAD_DURATION')
UNION ALL
SELECT 9, 'Erroneous', 'BAD_DISTANCE', 'Trip distance NULL or negative', 'Rejected',
       (SELECT COUNT(*) FROM etl_reject WHERE target_table = 'fact_trip' AND reason_code = 'BAD_DISTANCE')
UNION ALL
SELECT 10, 'Erroneous', 'DISTANCE_MAX', 'Trip distance > 200 miles (e.g. 77,463.55 mi billed $22.75)', 'Rejected',
       (SELECT COUNT(*) FROM etl_reject WHERE target_table = 'fact_trip' AND reason_code = 'DISTANCE_MAX')
UNION ALL
SELECT 11, 'Erroneous', 'IMPLIED_SPEED', 'Distance / duration implies > 80 mph', 'Rejected',
       (SELECT COUNT(*) FROM etl_reject WHERE target_table = 'fact_trip' AND reason_code = 'IMPLIED_SPEED')
UNION ALL
SELECT 12, 'Misleading', 'NEGATIVE_AMOUNT', 'Negative fare, total, or cbd_congestion_fee (e.g. -0.75)', 'Rejected',
       (SELECT COUNT(*) FROM etl_reject WHERE target_table = 'fact_trip' AND reason_code = 'NEGATIVE_AMOUNT')
UNION ALL
SELECT 13, 'Format conflict', 'SCHEMA_DRIFT', 'cbd_congestion_fee column absent from pre-toll (2024) files',
       'Defaulted to 0',
       (SELECT COUNT(*) FROM v_trip_clean WHERE cbd_congestion_fee IS NULL)
UNION ALL
SELECT 15, 'Missing', 'MTA_MISSING_TS', 'MTA toll date or 10-minute block is NULL', 'Rejected',
       (SELECT COUNT(*) FROM etl_reject WHERE target_table = 'fact_crz_entry' AND reason_code = 'MISSING_TS')
UNION ALL
SELECT 16, 'Erroneous', 'MTA_OUT_OF_WINDOW', 'MTA toll date outside the study window', 'Rejected',
       (SELECT COUNT(*) FROM etl_reject WHERE target_table = 'fact_crz_entry' AND reason_code = 'OUT_OF_WINDOW')
UNION ALL
SELECT 17, 'Erroneous', 'MTA_BAD_COUNT', 'MTA entry count NULL or negative', 'Rejected',
       (SELECT COUNT(*) FROM etl_reject WHERE target_table = 'fact_crz_entry' AND reason_code = 'BAD_COUNT')
UNION ALL
SELECT 18, 'Erroneous', 'MTA_DUPLICATE', 'Duplicate MTA grain row', 'Rejected',
       (SELECT COUNT(*) FROM etl_reject WHERE target_table = 'fact_crz_entry' AND reason_code = 'DUPLICATE')
UNION ALL
SELECT 19, 'Semantic conflict', 'EXCLUDED_GT_CRZ',
       'Excluded Roadway Entries > CRZ Entries: separate counts (FDR / West Side Hwy), not a subset; both stored',
       'Kept, documented',
       (SELECT COUNT(*) FROM v_mta_clean WHERE excluded_roadway_entries > crz_entries);


-- =============================================================================
-- STEP 5: DIMENSION LOAD   (sql/04_load_dimensions.sql)
-- =============================================================================
-- Step 5: load dimensions before facts.
-- The Unknown row goes in first (key -1; 19000101 in dim_date and 0 in dim_time, to keep their key formats), then members in natural-key order so keys match on every rerun.
USE team3_dw;
SET SESSION cte_max_recursion_depth = 10000;

-- dim_date: built from the calendar range CAL_START..CAL_END
INSERT INTO dim_date VALUES
    (19000101, NULL, 0, 0, 'Unknown', FALSE, FALSE, NULL, 0, 0, 'Unknown', 'Unknown', 0, 'Unknown', 0, 'Unknown');

INSERT INTO dim_date
WITH RECURSIVE cal (d) AS (
    SELECT DATE('2024-01-01')
    UNION ALL
    SELECT d + INTERVAL 1 DAY FROM cal WHERE d < DATE('2025-12-31')
)
SELECT CAST(DATE_FORMAT(cal.d, '%Y%m%d') AS UNSIGNED),
       cal.d,
       DAY(cal.d),
       WEEKDAY(cal.d) + 1,
       DAYNAME(cal.d),
       WEEKDAY(cal.d) >= 5,
       h.holiday_date IS NOT NULL,
       h.holiday_name,
       WEEK(cal.d, 3),
       MONTH(cal.d),
       MONTHNAME(cal.d),
       DATE_FORMAT(cal.d, '%Y-%m'),
       QUARTER(cal.d),
       CONCAT(YEAR(cal.d), '-Q', QUARTER(cal.d)),
       YEAR(cal.d),
       IF(cal.d >= DATE('2025-01-05'), 'Post-toll', 'Pre-toll')     -- toll_phase
FROM cal
LEFT JOIN team3_stg.stg_holiday AS h ON h.holiday_date = cal.d
ORDER BY cal.d;

-- dim_time: 144 ten-minute buckets
-- Day parts follow common NYC traffic periods:
--   Overnight 00-04, AM Peak 05-09, Midday 10-15, PM Peak 16-19, Evening 20-23
INSERT INTO dim_time VALUES (0, NULL, 'UNK', 99, 'Unknown', 'Unknown');

INSERT INTO dim_time
WITH RECURSIVE b (i) AS (
    SELECT 0
    UNION ALL
    SELECT i + 1 FROM b WHERE i < 143
)
SELECT i + 1,
       SEC_TO_TIME(i * 600),
       TIME_FORMAT(SEC_TO_TIME(i * 600), '%H:%i'),
       i DIV 6,
       CONCAT(LPAD(i DIV 6, 2, '0'), ':00-', LPAD(i DIV 6, 2, '0'), ':59'),
       CASE WHEN i DIV 6 < 5  THEN 'Overnight'
            WHEN i DIV 6 < 10 THEN 'AM Peak'
            WHEN i DIV 6 < 16 THEN 'Midday'
            WHEN i DIV 6 < 20 THEN 'PM Peak'
            ELSE 'Evening' END
FROM b
ORDER BY i;

-- dim_zone: TLC zone lookup + MTA CBD crosswalk (in_crz)   SCD Type 1
INSERT INTO dim_zone (zone_key, location_id, zone_name, borough, service_zone, in_crz, crz_label)
VALUES (-1, -1, 'Unknown', 'Unknown', 'Unknown', FALSE, 'Unknown');

INSERT INTO dim_zone (location_id, zone_name, borough, service_zone, in_crz, crz_label)
SELECT z.location_id, z.zone_name, z.borough, z.service_zone,
       c.location_id IS NOT NULL,
       IF(c.location_id IS NOT NULL, 'Inside CRZ', 'Outside CRZ')
FROM team3_stg.stg_zone AS z
LEFT JOIN team3_stg.stg_crz_zone AS c ON c.location_id = z.location_id
WHERE z.location_id IS NOT NULL
ORDER BY z.location_id;

-- dim_service: SCD Type 2 on cbd_fee_rate
-- (a) initial load: the earliest version of every service
-- (b) change processing: when the scheduled rate differs from the current
--     row, expire the current row (end_date = day before change,
--     is_current = 0) and insert a new current row.
--     Block (b) is idempotent; rerun it once per future fee change.
INSERT INTO dim_service (service_key, service_code, provider_name, service_type, service_category,
                         cbd_fee_rate, effective_date, end_date, is_current)
VALUES (-1, 'UNKNOWN', 'Unknown', 'Unknown', 'Unknown', 0.00, '1900-01-01', '9999-12-31', TRUE);

-- (a) initial versions
INSERT INTO dim_service (service_code, provider_name, service_type, service_category,
                         cbd_fee_rate, effective_date, end_date, is_current)
SELECT f.service_code, f.provider_name, f.service_type, f.service_category,
       f.cbd_fee_rate, f.effective_date, '9999-12-31', TRUE
FROM team3_stg.stg_fee_schedule AS f
WHERE f.effective_date = (SELECT MIN(f2.effective_date) FROM team3_stg.stg_fee_schedule AS f2
                          WHERE f2.service_code = f.service_code)
ORDER BY f.service_code;

-- (b) change batch: the next scheduled version after each current row
DROP TEMPORARY TABLE IF EXISTS tmp_service_change;
CREATE TEMPORARY TABLE tmp_service_change AS
SELECT f.*
FROM team3_stg.stg_fee_schedule AS f
JOIN dim_service AS d
  ON d.service_code = f.service_code AND d.is_current = TRUE
WHERE f.effective_date > d.effective_date
  AND f.cbd_fee_rate <> d.cbd_fee_rate
  AND f.effective_date = (SELECT MIN(f2.effective_date) FROM team3_stg.stg_fee_schedule AS f2
                          WHERE f2.service_code = f.service_code AND f2.effective_date > d.effective_date);

UPDATE dim_service AS d
JOIN tmp_service_change AS c ON c.service_code = d.service_code
SET d.end_date = c.effective_date - INTERVAL 1 DAY,
    d.is_current = FALSE
WHERE d.is_current = TRUE;

INSERT INTO dim_service (service_code, provider_name, service_type, service_category,
                         cbd_fee_rate, effective_date, end_date, is_current)
SELECT c.service_code, c.provider_name, c.service_type, c.service_category,
       c.cbd_fee_rate, c.effective_date, '9999-12-31', TRUE
FROM tmp_service_change AS c
ORDER BY c.service_code;

DROP TEMPORARY TABLE tmp_service_change;

-- dim_payment: TLC data dictionary codes + explicit HVFHS member
INSERT INTO dim_payment (payment_key, payment_type_code, payment_desc, payment_group)
VALUES (-1, -1, 'Unknown', 'Unknown');
INSERT INTO dim_payment (payment_type_code, payment_desc, payment_group) VALUES
    (0,  'Flex fare trip',                  'Other'),
    (1,  'Credit card',                     'Card'),
    (2,  'Cash',                            'Cash'),
    (3,  'No charge',                       'Non-revenue'),
    (4,  'Dispute',                         'Non-revenue'),
    (5,  'Unknown (TLC code 5)',            'Unknown'),
    (6,  'Voided trip',                     'Non-revenue'),
    (99, 'Not reported (HVFHS app payment)', 'Not reported');

-- dim_rate_code: TLC data dictionary codes + explicit HVFHS member
INSERT INTO dim_rate_code (rate_key, ratecode_id, rate_desc, is_airport_rate)
VALUES (-1, -1, 'Unknown', FALSE);
INSERT INTO dim_rate_code (ratecode_id, rate_desc, is_airport_rate) VALUES
    (1,   'Standard rate',             FALSE),
    (2,   'JFK',                       TRUE),
    (3,   'Newark',                    TRUE),
    (4,   'Nassau or Westchester',     FALSE),
    (5,   'Negotiated fare',           FALSE),
    (6,   'Group ride',                FALSE),
    (99,  'Null / unknown (TLC code)', FALSE),
    (900, 'Not applicable (HVFHS)',    FALSE);

-- dim_crossing and dim_vehicle_class: distinct members found in MTA staging
INSERT INTO dim_crossing (crossing_key, detection_group, detection_region)
VALUES (-1, 'Unknown', 'Unknown');
INSERT INTO dim_crossing (detection_group, detection_region)
SELECT detection_group, MIN(COALESCE(detection_region, 'Unknown'))
FROM team3_stg.stg_mta
WHERE detection_group IS NOT NULL AND detection_group <> ''
GROUP BY detection_group
ORDER BY detection_group;

INSERT INTO dim_vehicle_class (vehicle_class_key, vehicle_class, class_group)
VALUES (-1, 'Unknown', 'Unknown');
INSERT INTO dim_vehicle_class (vehicle_class, class_group)
SELECT vehicle_class,
       CASE WHEN vehicle_class LIKE '%TLC%'   THEN 'TLC'
            WHEN vehicle_class LIKE '%Truck%' OR vehicle_class LIKE '%Bus%' THEN 'Commercial'
            WHEN vehicle_class LIKE '%Car%'   OR vehicle_class LIKE '%Motorcycle%' THEN 'Passenger'
            ELSE 'Other' END
FROM team3_stg.stg_mta
WHERE vehicle_class IS NOT NULL AND vehicle_class <> ''
GROUP BY vehicle_class
ORDER BY vehicle_class;


-- =============================================================================
-- STEP 6: SURROGATE KEY LOOKUP AND FACT LOAD   (sql/05_load_facts.sql)
-- =============================================================================
-- Step 6: look up surrogate keys and load the fact tables.
-- A natural key with no match gets the Unknown row (-1; 19000101 for date, 0 for time), never NULL.
-- Rows are inserted in source order so trip_key is the same on every rerun.
USE team3_dw;

-- fact_trip  (grain: one completed trip)
INSERT INTO fact_trip (pickup_date_key, pickup_time_key, pu_zone_key, do_zone_key, service_key,
                       payment_key, rate_key, source_file, source_row_num, trip_count,
                       passenger_count, trip_distance_mi, trip_duration_sec, fare_amount, tip_amount,
                       tolls_amount, congestion_surcharge, airport_fee, cbd_congestion_fee,
                       other_surcharges, total_amount)
SELECT COALESCE(d.date_key, 19000101),
       COALESCE(tm.time_key, 0),
       COALESCE(pz.zone_key, -1),
       COALESCE(dz.zone_key, -1),
       COALESCE(sv.service_key, -1),
       COALESCE(p.payment_key, -1),
       COALESCE(r.rate_key, -1),
       t.source_file,
       t.source_row_num,
       1,
       t.passenger_count,
       t.trip_distance,
       t.trip_duration_sec,
       t.fare_amount,
       COALESCE(t.tip_amount, 0),
       COALESCE(t.tolls_amount, 0),
       COALESCE(t.congestion_surcharge, 0),     -- NULL_SURCHARGE rule: default 0
       COALESCE(t.airport_fee, 0),              -- NULL_SURCHARGE rule: default 0
       COALESCE(t.cbd_congestion_fee, 0),       -- SCHEMA_DRIFT rule: absent before 2025 -> 0
       COALESCE(t.other_surcharges, 0),
       t.total_amount
FROM team3_stg.v_trip_clean AS t
LEFT JOIN dim_date      AS d  ON d.full_date = DATE(t.pickup_dt)
LEFT JOIN dim_time      AS tm ON tm.bucket_start = MAKETIME(HOUR(t.pickup_dt),
                                                            MINUTE(t.pickup_dt) - MINUTE(t.pickup_dt) % 10, 0)
LEFT JOIN dim_zone      AS pz ON pz.location_id = t.pu_location_id
LEFT JOIN dim_zone      AS dz ON dz.location_id = t.do_location_id
LEFT JOIN dim_service   AS sv ON sv.service_code = t.service_code
                             AND DATE(t.pickup_dt) BETWEEN sv.effective_date AND sv.end_date   -- SCD Type 2 lookup
LEFT JOIN dim_payment   AS p  ON p.payment_type_code = t.payment_type
LEFT JOIN dim_rate_code AS r  ON r.ratecode_id = t.ratecode_id
ORDER BY t.source_file, t.source_row_num;

-- fact_crz_entry  (grain: 10-minute block x detection group x vehicle class)
INSERT INTO fact_crz_entry (date_key, time_key, crossing_key, vehicle_class_key,
                            crz_entries, excluded_roadway_entries)
SELECT COALESCE(d.date_key, 19000101),
       COALESCE(tm.time_key, 0),
       COALESCE(c.crossing_key, -1),
       COALESCE(v.vehicle_class_key, -1),
       m.crz_entries,
       m.excluded_roadway_entries
FROM team3_stg.v_mta_clean AS m
LEFT JOIN dim_date          AS d  ON d.full_date = m.toll_date
LEFT JOIN dim_time          AS tm ON tm.bucket_start = m.block_start
LEFT JOIN dim_crossing      AS c  ON c.detection_group = m.detection_group
LEFT JOIN dim_vehicle_class AS v  ON v.vehicle_class = m.vehicle_class
ORDER BY m.source_file, m.source_row_num;

-- Data-quality rules that need the dimensions (logged after the lookup)
INSERT INTO team3_stg.etl_dq_log
SELECT 5, 'Missing', 'UNKNOWN_CODE', 'Trip zone, payment or rate code not found in its dimension',
       'Mapped to Unknown (-1)',
       (SELECT COUNT(*) FROM fact_trip
        WHERE pu_zone_key = -1 OR do_zone_key = -1 OR payment_key = -1 OR rate_key = -1)
UNION ALL
SELECT 14, 'Format conflict', 'ZONE_CROSSWALK',
       'TLC integer zone IDs vs MTA named crossings; TLC zones flagged in_crz via MTA crosswalk',
       'Mapped to member',
       (SELECT COUNT(*) FROM dim_zone WHERE in_crz = TRUE);


-- =============================================================================
-- STEP 7: LOAD VERIFICATION   (sql/06_verify.sql)
-- =============================================================================
-- Step 7: load verification. The output goes in the design log.
-- Extract log, reconciliation, grain checks, orphan checks, data quality counts, and a row hash for reruns.
USE team3_dw;

-- 1. Extract log
SELECT source_file, source_kind, raw_rows, staged_rows, notes
FROM team3_stg.extract_log
ORDER BY source_kind, source_file;

-- 2. Reconciliation table
--    source_rows    = rows arriving from staging / reference input
--    generated_rows = rows the warehouse creates itself (Unknown member)
--    balanced       = source + generated = loaded + rejected
SELECT r.warehouse_table, r.source_rows, r.generated_rows, r.loaded_rows, r.rejected_rows,
       IF(r.source_rows + r.generated_rows = r.loaded_rows + r.rejected_rows, 'YES', 'NO') AS balanced
FROM (
    SELECT 1 AS ord, 'dim_date' AS warehouse_table,
           DATEDIFF(DATE('2025-12-31'), DATE('2024-01-01')) + 1 AS source_rows, 1 AS generated_rows,
           (SELECT COUNT(*) FROM dim_date) AS loaded_rows, 0 AS rejected_rows
    UNION ALL
    SELECT 2, 'dim_time', 144, 1, (SELECT COUNT(*) FROM dim_time), 0
    UNION ALL
    SELECT 3, 'dim_zone', (SELECT COUNT(*) FROM team3_stg.stg_zone), 1,
           (SELECT COUNT(*) FROM dim_zone),
           (SELECT COUNT(*) FROM team3_stg.stg_zone WHERE location_id IS NULL)
    UNION ALL
    SELECT 4, 'dim_service', (SELECT COUNT(*) FROM team3_stg.stg_fee_schedule), 1,
           (SELECT COUNT(*) FROM dim_service), 0
    UNION ALL
    SELECT 5, 'dim_payment', 8, 1, (SELECT COUNT(*) FROM dim_payment), 0
    UNION ALL
    SELECT 6, 'dim_rate_code', 8, 1, (SELECT COUNT(*) FROM dim_rate_code), 0
    UNION ALL
    SELECT 7, 'dim_crossing',
           (SELECT COUNT(DISTINCT detection_group) FROM team3_stg.stg_mta
            WHERE detection_group IS NOT NULL AND detection_group <> ''), 1,
           (SELECT COUNT(*) FROM dim_crossing), 0
    UNION ALL
    SELECT 8, 'dim_vehicle_class',
           (SELECT COUNT(DISTINCT vehicle_class) FROM team3_stg.stg_mta
            WHERE vehicle_class IS NOT NULL AND vehicle_class <> ''), 1,
           (SELECT COUNT(*) FROM dim_vehicle_class), 0
    UNION ALL
    SELECT 9, 'fact_trip', (SELECT COUNT(*) FROM team3_stg.stg_trip), 0,
           (SELECT COUNT(*) FROM fact_trip),
           (SELECT COUNT(*) FROM team3_stg.etl_reject WHERE target_table = 'fact_trip')
    UNION ALL
    SELECT 10, 'fact_crz_entry', (SELECT COUNT(*) FROM team3_stg.stg_mta), 0,
           (SELECT COUNT(*) FROM fact_crz_entry),
           (SELECT COUNT(*) FROM team3_stg.etl_reject WHERE target_table = 'fact_crz_entry')
) AS r
ORDER BY r.ord;

-- 3a. Grain check: fact_trip (no two rows share the same trip identity)
SELECT source_file, source_row_num, COUNT(*) AS n
FROM fact_trip
GROUP BY source_file, source_row_num
HAVING COUNT(*) > 1;

-- 3b. Grain check: fact_crz_entry
SELECT date_key, time_key, crossing_key, vehicle_class_key, COUNT(*) AS n
FROM fact_crz_entry
GROUP BY date_key, time_key, crossing_key, vehicle_class_key
HAVING COUNT(*) > 1;

-- 4. Orphan checks, one per dimension foreign key
SELECT 'fact_trip.pickup_date_key' AS fk, COUNT(*) AS orphan_rows
FROM fact_trip AS f LEFT JOIN dim_date AS d ON f.pickup_date_key = d.date_key WHERE d.date_key IS NULL;

SELECT 'fact_trip.pickup_time_key' AS fk, COUNT(*) AS orphan_rows
FROM fact_trip AS f LEFT JOIN dim_time AS d ON f.pickup_time_key = d.time_key WHERE d.time_key IS NULL;

SELECT 'fact_trip.pu_zone_key' AS fk, COUNT(*) AS orphan_rows
FROM fact_trip AS f LEFT JOIN dim_zone AS d ON f.pu_zone_key = d.zone_key WHERE d.zone_key IS NULL;

SELECT 'fact_trip.do_zone_key' AS fk, COUNT(*) AS orphan_rows
FROM fact_trip AS f LEFT JOIN dim_zone AS d ON f.do_zone_key = d.zone_key WHERE d.zone_key IS NULL;

SELECT 'fact_trip.service_key' AS fk, COUNT(*) AS orphan_rows
FROM fact_trip AS f LEFT JOIN dim_service AS d ON f.service_key = d.service_key WHERE d.service_key IS NULL;

SELECT 'fact_trip.payment_key' AS fk, COUNT(*) AS orphan_rows
FROM fact_trip AS f LEFT JOIN dim_payment AS d ON f.payment_key = d.payment_key WHERE d.payment_key IS NULL;

SELECT 'fact_trip.rate_key' AS fk, COUNT(*) AS orphan_rows
FROM fact_trip AS f LEFT JOIN dim_rate_code AS d ON f.rate_key = d.rate_key WHERE d.rate_key IS NULL;

SELECT 'fact_crz_entry.date_key' AS fk, COUNT(*) AS orphan_rows
FROM fact_crz_entry AS f LEFT JOIN dim_date AS d ON f.date_key = d.date_key WHERE d.date_key IS NULL;

SELECT 'fact_crz_entry.time_key' AS fk, COUNT(*) AS orphan_rows
FROM fact_crz_entry AS f LEFT JOIN dim_time AS d ON f.time_key = d.time_key WHERE d.time_key IS NULL;

SELECT 'fact_crz_entry.crossing_key' AS fk, COUNT(*) AS orphan_rows
FROM fact_crz_entry AS f LEFT JOIN dim_crossing AS d ON f.crossing_key = d.crossing_key WHERE d.crossing_key IS NULL;

SELECT 'fact_crz_entry.vehicle_class_key' AS fk, COUNT(*) AS orphan_rows
FROM fact_crz_entry AS f LEFT JOIN dim_vehicle_class AS d ON f.vehicle_class_key = d.vehicle_class_key
WHERE d.vehicle_class_key IS NULL;

-- 5. Data-quality rule counts (data quality slide)
SELECT rule_order, issue_category, rule_code, action_taken, rows_affected, rule_text
FROM team3_stg.etl_dq_log
ORDER BY rule_order;

-- 6. Determinism fingerprint: rerun the whole pipeline and these values must not change
SELECT 'fact_trip' AS fact_table, COUNT(*) AS row_count, SUM(total_amount) AS sum_total_amount,
       SUM(trip_distance_mi) AS sum_distance,
       BIT_XOR(CRC32(CONCAT_WS('|', trip_key, source_file, source_row_num, pickup_date_key, pickup_time_key,
                               pu_zone_key, do_zone_key, service_key, total_amount))) AS row_hash
FROM fact_trip
UNION ALL
SELECT 'fact_crz_entry', COUNT(*), SUM(crz_entries), SUM(excluded_roadway_entries),
       BIT_XOR(CRC32(CONCAT_WS('|', date_key, time_key, crossing_key, vehicle_class_key,
                               crz_entries, excluded_roadway_entries)))
FROM fact_crz_entry;


-- =============================================================================
-- STEP 8: SUMMARY TABLE   (sql/07_summary_table.sql)
-- =============================================================================
-- Step 8: summary table for the heavy roll-ups.
-- agg_trip_daily stores fact_trip already rolled up to one row per
-- pickup date x service version x dropoff zone. It is a materialized cuboid of the
-- trip cube: every measure in it is additive, so any coarser level of date, service
-- or dropoff zone can be computed from it with the same answer as from fact_trip.
-- Q1 (roll-up) and Q3 (drill-down) read it instead of the 5.7M-row fact table.
USE team3_dw;

DROP TABLE IF EXISTS agg_trip_daily;
CREATE TABLE agg_trip_daily (
    pickup_date_key     INT           NOT NULL,
    service_key         INT           NOT NULL,
    do_zone_key         INT           NOT NULL,
    trip_count          INT           NOT NULL,     -- additive
    trip_distance_mi    DECIMAL(14,2) NOT NULL,     -- additive
    trip_duration_sec   BIGINT        NOT NULL,     -- additive
    fare_amount         DECIMAL(14,2) NOT NULL,     -- additive
    cbd_congestion_fee  DECIMAL(14,2) NOT NULL,     -- additive
    total_amount        DECIMAL(14,2) NOT NULL,     -- additive
    PRIMARY KEY (pickup_date_key, service_key, do_zone_key),   -- the grain of the summary
    KEY ix_agg_do_zone (do_zone_key),                         -- filter to dropoffs inside the CRZ
    KEY ix_agg_service (service_key),
    CONSTRAINT fk_agg_date    FOREIGN KEY (pickup_date_key) REFERENCES dim_date (date_key),
    CONSTRAINT fk_agg_service FOREIGN KEY (service_key)     REFERENCES dim_service (service_key),
    CONSTRAINT fk_agg_do_zone FOREIGN KEY (do_zone_key)     REFERENCES dim_zone (zone_key)
) ENGINE=InnoDB;

INSERT INTO agg_trip_daily
SELECT pickup_date_key, service_key, do_zone_key,
       SUM(trip_count), SUM(trip_distance_mi), SUM(trip_duration_sec),
       SUM(fare_amount), SUM(cbd_congestion_fee), SUM(total_amount)
FROM fact_trip
GROUP BY pickup_date_key, service_key, do_zone_key;

-- Reconciliation: the summary must hold exactly the same totals as the fact table.
SELECT 'fact_trip' AS source_table, COUNT(*) AS table_rows, SUM(trip_count) AS trips,
       SUM(fare_amount) AS fare, SUM(cbd_congestion_fee) AS cbd_fee, SUM(total_amount) AS total
FROM fact_trip
UNION ALL
SELECT 'agg_trip_daily', COUNT(*), SUM(trip_count),
       SUM(fare_amount), SUM(cbd_congestion_fee), SUM(total_amount)
FROM agg_trip_daily;
