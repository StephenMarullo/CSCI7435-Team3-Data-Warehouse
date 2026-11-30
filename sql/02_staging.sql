-- Step 3: staging schema team3_stg (OLAP queries never use it).
-- Loads the CSVs in the data folder. The paths are relative to the repository root, so run this through run_all.sql.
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
