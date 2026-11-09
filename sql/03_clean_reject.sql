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
