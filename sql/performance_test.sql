-- Physical design test: the agg_trip_daily summary table (step 8).
-- Same question (Q1: trips into the CRZ by month, 2024 vs 2025) answered two ways.
-- BEFORE reads the 5.7M-row fact_trip; AFTER reads the 243,677-row summary table.
-- EXPLAIN ANALYZE runs each query and reports the plan, the rows read and the actual time.
-- The two queries return identical results (see results/performance_output.txt).
USE team3_dw;

-- BEFORE: base fact table
EXPLAIN ANALYZE
SELECT d.quarter_num, d.month_num,
       SUM(CASE WHEN d.year_num = 2024 THEN f.trip_count END) * 50 AS trips_2024,
       SUM(CASE WHEN d.year_num = 2025 THEN f.trip_count END) * 50 AS trips_2025,
       ROUND(SUM(CASE WHEN d.year_num = 2025 THEN f.fare_amount END)
           / SUM(CASE WHEN d.year_num = 2025 THEN f.trip_distance_mi END), 2) AS fare_mi_2025
FROM fact_trip AS f
JOIN dim_date AS d  ON d.date_key = f.pickup_date_key
JOIN dim_zone AS dz ON dz.zone_key = f.do_zone_key
WHERE dz.in_crz = TRUE
GROUP BY d.quarter_num, d.month_num WITH ROLLUP;

-- AFTER: summary table
EXPLAIN ANALYZE
SELECT d.quarter_num, d.month_num,
       SUM(CASE WHEN d.year_num = 2024 THEN a.trip_count END) * 50 AS trips_2024,
       SUM(CASE WHEN d.year_num = 2025 THEN a.trip_count END) * 50 AS trips_2025,
       ROUND(SUM(CASE WHEN d.year_num = 2025 THEN a.fare_amount END)
           / SUM(CASE WHEN d.year_num = 2025 THEN a.trip_distance_mi END), 2) AS fare_mi_2025
FROM agg_trip_daily AS a
JOIN dim_date AS d  ON d.date_key = a.pickup_date_key
JOIN dim_zone AS dz ON dz.zone_key = a.do_zone_key
WHERE dz.in_crz = TRUE
GROUP BY d.quarter_num, d.month_num WITH ROLLUP;

-- Timing: run each version three times
SET @t0 = NOW(6);
SELECT COUNT(*) INTO @n FROM (
    SELECT d.quarter_num, d.month_num, SUM(f.trip_count) FROM fact_trip f
    JOIN dim_date d ON d.date_key = f.pickup_date_key JOIN dim_zone dz ON dz.zone_key = f.do_zone_key
    WHERE dz.in_crz = TRUE GROUP BY d.quarter_num, d.month_num WITH ROLLUP) x;
SET @t1 = NOW(6);
SELECT COUNT(*) INTO @n FROM (
    SELECT d.quarter_num, d.month_num, SUM(f.trip_count) FROM fact_trip f
    JOIN dim_date d ON d.date_key = f.pickup_date_key JOIN dim_zone dz ON dz.zone_key = f.do_zone_key
    WHERE dz.in_crz = TRUE GROUP BY d.quarter_num, d.month_num WITH ROLLUP) x;
SET @t2 = NOW(6);
SELECT COUNT(*) INTO @n FROM (
    SELECT d.quarter_num, d.month_num, SUM(f.trip_count) FROM fact_trip f
    JOIN dim_date d ON d.date_key = f.pickup_date_key JOIN dim_zone dz ON dz.zone_key = f.do_zone_key
    WHERE dz.in_crz = TRUE GROUP BY d.quarter_num, d.month_num WITH ROLLUP) x;
SET @t3 = NOW(6);
SELECT COUNT(*) INTO @n FROM (
    SELECT d.quarter_num, d.month_num, SUM(a.trip_count) FROM agg_trip_daily a
    JOIN dim_date d ON d.date_key = a.pickup_date_key JOIN dim_zone dz ON dz.zone_key = a.do_zone_key
    WHERE dz.in_crz = TRUE GROUP BY d.quarter_num, d.month_num WITH ROLLUP) x;
SET @t4 = NOW(6);
SELECT COUNT(*) INTO @n FROM (
    SELECT d.quarter_num, d.month_num, SUM(a.trip_count) FROM agg_trip_daily a
    JOIN dim_date d ON d.date_key = a.pickup_date_key JOIN dim_zone dz ON dz.zone_key = a.do_zone_key
    WHERE dz.in_crz = TRUE GROUP BY d.quarter_num, d.month_num WITH ROLLUP) x;
SET @t5 = NOW(6);
SELECT COUNT(*) INTO @n FROM (
    SELECT d.quarter_num, d.month_num, SUM(a.trip_count) FROM agg_trip_daily a
    JOIN dim_date d ON d.date_key = a.pickup_date_key JOIN dim_zone dz ON dz.zone_key = a.do_zone_key
    WHERE dz.in_crz = TRUE GROUP BY d.quarter_num, d.month_num WITH ROLLUP) x;
SET @t6 = NOW(6);

SELECT 'BEFORE: fact_trip' AS version,
       ROUND(TIMESTAMPDIFF(MICROSECOND, @t0, @t1) / 1e6, 2) AS run1_sec,
       ROUND(TIMESTAMPDIFF(MICROSECOND, @t1, @t2) / 1e6, 2) AS run2_sec,
       ROUND(TIMESTAMPDIFF(MICROSECOND, @t2, @t3) / 1e6, 2) AS run3_sec,
       ROUND(TIMESTAMPDIFF(MICROSECOND, @t0, @t3) / 3e6, 2) AS avg_sec
UNION ALL
SELECT 'AFTER: agg_trip_daily',
       ROUND(TIMESTAMPDIFF(MICROSECOND, @t3, @t4) / 1e6, 2),
       ROUND(TIMESTAMPDIFF(MICROSECOND, @t4, @t5) / 1e6, 2),
       ROUND(TIMESTAMPDIFF(MICROSECOND, @t5, @t6) / 1e6, 2),
       ROUND(TIMESTAMPDIFF(MICROSECOND, @t3, @t6) / 3e6, 2);
