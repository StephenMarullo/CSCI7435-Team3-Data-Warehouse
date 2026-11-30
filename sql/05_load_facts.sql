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
