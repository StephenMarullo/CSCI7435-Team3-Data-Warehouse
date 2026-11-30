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
