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
