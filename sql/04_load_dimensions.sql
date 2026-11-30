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
