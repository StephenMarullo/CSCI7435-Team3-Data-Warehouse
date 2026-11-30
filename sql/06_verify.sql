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
