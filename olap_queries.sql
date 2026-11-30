-- Team 3, CSCI 7435 Final Project: OLAP queries for MySQL 8
-- Run after schema_load.sql:   mysql -u root -p --table team3_dw < olap_queries.sql
--
-- Each query answers one business question. For each one:
--   the business question and who uses the answer,
--   the OLAP operations and the hierarchy steps it moves along,
--   the C1-C4 decomposition, with each SQL clause labeled by the step it implements,
--   and the result with the decision it supports (see results/olap_output.txt).
--
-- TLC trips are a fixed-seed 2% sample, so trip counts and dollar totals are
-- multiplied by 50 (est_ = estimated full volume). Shares and ratios need no scaling.
-- Fare per mile and mph are ratios of sums. They are calculated here, never stored.
USE team3_dw;


-- =============================================================================
-- Q1  ROLL-UP + PIVOT      Hierarchy: Date (day -> month -> quarter -> Jan-Jun)
-- Business question 1: Did trips into the Congestion Relief Zone (CRZ) fall after
--   the toll, and did fare per mile and trip speed change, Jan-Jun 2024 vs 2025?
-- Who uses it: MTA congestion pricing planners deciding whether the toll is
--   meeting its traffic goal.
-- Base cuboid: agg_trip_daily = day x service x dropoff zone (summary table).
--   C1 = Slice the base cuboid on Dropoff zone: in_crz = TRUE
--   C2 = Roll-up C1 on Date (day -> month) and Service (service code -> all)
--   C3 = Pivot C2: move Date.year from rows to columns (2024 | 2025)
--   C4 = Roll-up C3 on Date (month -> quarter -> Jan-Jun) for subtotal rows
-- =============================================================================
SELECT IF(GROUPING(d.quarter_num), 'Jan-Jun', CONCAT('Q', d.quarter_num)) AS quarter,      -- C4 level label
       IF(GROUPING(d.month_num), '-- total', MAX(d.month_name))            AS month,        -- C2 month level
       SUM(CASE WHEN d.year_num = 2024 THEN a.trip_count END) * 50          AS trips_2024,   -- C3 pivot
       SUM(CASE WHEN d.year_num = 2025 THEN a.trip_count END) * 50          AS trips_2025,   -- C3 pivot
       ROUND(100 * (SUM(CASE WHEN d.year_num = 2025 THEN a.trip_count END)
                  - SUM(CASE WHEN d.year_num = 2024 THEN a.trip_count END))
                  / SUM(CASE WHEN d.year_num = 2024 THEN a.trip_count END), 1) AS pct_change,
       ROUND(SUM(CASE WHEN d.year_num = 2024 THEN a.fare_amount END)
           / SUM(CASE WHEN d.year_num = 2024 THEN a.trip_distance_mi END), 2) AS fare_mi_2024, -- C3 pivot
       ROUND(SUM(CASE WHEN d.year_num = 2025 THEN a.fare_amount END)
           / SUM(CASE WHEN d.year_num = 2025 THEN a.trip_distance_mi END), 2) AS fare_mi_2025, -- C3 pivot
       ROUND(3600 * SUM(CASE WHEN d.year_num = 2024 THEN a.trip_distance_mi END)
                  / SUM(CASE WHEN d.year_num = 2024 THEN a.trip_duration_sec END), 1) AS mph_2024,
       ROUND(3600 * SUM(CASE WHEN d.year_num = 2025 THEN a.trip_distance_mi END)
                  / SUM(CASE WHEN d.year_num = 2025 THEN a.trip_duration_sec END), 1) AS mph_2025
FROM agg_trip_daily AS a
JOIN dim_date AS d  ON d.date_key = a.pickup_date_key
JOIN dim_zone AS dz ON dz.zone_key = a.do_zone_key
WHERE dz.in_crz = TRUE                                    -- C1 slice: dropoff inside the CRZ
GROUP BY d.quarter_num, d.month_num                       -- C2 roll-up to month (service rolled up to all)
         WITH ROLLUP;                                     -- C4 roll-up to quarter and Jan-Jun


-- =============================================================================
-- Q2  SLICE + ROLL-UP + DRILL-DOWN      Hierarchy: Pickup zone (zone -> borough -> zone)
-- Business question 2: After the toll, which riders carry the fee? What share of
--   trip revenue is the congestion fee by pickup borough, and within Manhattan,
--   which pickup zones generate the most fee revenue?
-- Who uses it: TLC policy and equity analysts deciding whether the fee burden
--   falls on the riders the policy targets.
-- Base cuboid: fact_trip = day x pickup zone (x the other dimensions).
--   C1 = Slice the base cuboid on Date: toll_phase = 'Post-toll'
--   C2 = Roll-up C1 on Pickup zone (zone -> borough)              -> Q2a result
--   C3 = Slice C2 on Pickup borough = 'Manhattan'
--   C4 = Drill-down C3 on Pickup zone (borough -> zone), top 10    -> Q2b result
-- =============================================================================
-- Q2a: C1 + C2
SELECT pz.borough                                                AS pickup_borough,   -- C2 borough level
       COUNT(*) * 50                                             AS est_trips,
       ROUND(SUM(f.cbd_congestion_fee) * 50)                     AS est_fee_revenue,
       ROUND(SUM(f.cbd_congestion_fee) / COUNT(*), 2)            AS fee_per_trip,
       ROUND(100 * SUM(f.cbd_congestion_fee) / SUM(f.total_amount), 2) AS fee_pct_of_revenue
FROM fact_trip AS f
JOIN dim_date AS d  ON d.date_key = f.pickup_date_key
JOIN dim_zone AS pz ON pz.zone_key = f.pu_zone_key
WHERE d.toll_phase = 'Post-toll'                         -- C1 slice: after the toll
GROUP BY pz.borough                                       -- C2 roll-up: zone -> borough
ORDER BY fee_pct_of_revenue DESC;

-- Q2b: C1 + C3 + C4
SELECT pz.zone_name                                              AS pickup_zone,      -- C4 zone level
       pz.crz_label,
       COUNT(*) * 50                                             AS est_trips,
       ROUND(SUM(f.cbd_congestion_fee) * 50)                     AS est_fee_revenue,
       ROUND(SUM(f.cbd_congestion_fee) / COUNT(*), 2)            AS fee_per_trip,
       ROUND(100 * SUM(f.cbd_congestion_fee) / SUM(f.total_amount), 2) AS fee_pct_of_revenue
FROM fact_trip AS f
JOIN dim_date AS d  ON d.date_key = f.pickup_date_key
JOIN dim_zone AS pz ON pz.zone_key = f.pu_zone_key
WHERE d.toll_phase = 'Post-toll'                         -- C1 slice: after the toll
  AND pz.borough = 'Manhattan'                            -- C3 slice: Manhattan only
GROUP BY pz.zone_name, pz.crz_label                       -- C4 drill-down: borough -> zone
ORDER BY est_fee_revenue DESC
LIMIT 10;


-- =============================================================================
-- Q3  DRILL-DOWN + PIVOT      Hierarchy: Service (category -> service type -> service code)
-- Business question 3: Did the taxi vs ride-hail mix for trips into the CRZ
--   shift after the toll, and which service (and its provider) gained or lost share?
-- Who uses it: taxi fleet owners and ride-hail operators deciding where to place
--   vehicles and how to price trips into the zone.
-- provider_name is shown as an attribute of each service code, not as a hierarchy
--   level, because one provider can run more than one service.
-- Base cuboid: agg_trip_daily = day x service x dropoff zone (summary table).
--   C1 = Slice the base cuboid on Dropoff zone: in_crz = TRUE
--   C2 = Roll-up C1 on Service (service code -> category) and Date (day -> toll phase)
--   C3 = Pivot C2: move Date.toll_phase from rows to columns (Pre-toll | Post-toll)
--   C4 = Drill-down C3 on Service (category -> service type -> service code)
-- =============================================================================
SELECT IF(GROUPING(s.service_category), 'All services', s.service_category) AS category,     -- C2 level
       IF(GROUPING(s.service_type),  '-- subtotal', s.service_type)         AS service_type, -- C4 level
       IF(GROUPING(s.service_code),  '-- subtotal', s.service_code)         AS service_code, -- C4 level
       IF(GROUPING(s.service_code),  '', MAX(s.provider_name))              AS provider,     -- attribute
       SUM(CASE WHEN d.toll_phase = 'Pre-toll'  THEN a.trip_count END) * 50 AS trips_pre,     -- C3 pivot
       SUM(CASE WHEN d.toll_phase = 'Post-toll' THEN a.trip_count END) * 50 AS trips_post,    -- C3 pivot
       ROUND(100 * SUM(CASE WHEN d.toll_phase = 'Pre-toll'  THEN a.trip_count END)
                 / MAX(t.pre_total), 1)                                  AS share_pre,
       ROUND(100 * SUM(CASE WHEN d.toll_phase = 'Post-toll' THEN a.trip_count END)
                 / MAX(t.post_total), 1)                                 AS share_post
FROM agg_trip_daily AS a
JOIN dim_date    AS d  ON d.date_key = a.pickup_date_key
JOIN dim_zone    AS dz ON dz.zone_key = a.do_zone_key
JOIN dim_service AS s  ON s.service_key = a.service_key
CROSS JOIN (SELECT SUM(CASE WHEN d2.toll_phase = 'Pre-toll'  THEN a2.trip_count END) AS pre_total,
                   SUM(CASE WHEN d2.toll_phase = 'Post-toll' THEN a2.trip_count END) AS post_total
            FROM agg_trip_daily AS a2
            JOIN dim_date AS d2 ON d2.date_key = a2.pickup_date_key
            JOIN dim_zone AS z2 ON z2.zone_key = a2.do_zone_key
            WHERE z2.in_crz = TRUE) AS t
WHERE dz.in_crz = TRUE                                                   -- C1 slice: dropoff inside the CRZ
GROUP BY s.service_category, s.service_type, s.service_code              -- C4 drill-down: category -> type -> code
         WITH ROLLUP;                                                    -- C2 category subtotals kept beside the detail


-- =============================================================================
-- Q4  DICE + ROLL-UP + DRILL-ACROSS      Hierarchy: Time (10-min bucket -> hour -> day part)
-- Business question 4: At what times of day do TLC vehicles enter the CRZ, and
--   how many of those entries carry a trip that ends inside the zone?
-- Who uses it: MTA and NYC DOT traffic operations deciding which time windows the
--   toll and enforcement should target.
-- Base cuboids: fact_crz_entry = 10-min block x crossing x vehicle class (MTA counts)
--               fact_trip      = trip (TLC), joined only through the conformed dim_time.
--   C1 = Dice fact_crz_entry on Vehicle class (class_group = 'TLC') and
--        Date (weekday, not a holiday)
--   C2 = Roll-up C1 on Time (10-min bucket -> hour -> day part) and Date (day -> average day)
--   C3 = Dice fact_trip on Date (post-toll weekday, not a holiday), Pickup zone
--        (outside CRZ) and Dropoff zone (inside CRZ); roll-up Time to day part
--   C4 = Drill-across: join C2 and C3 on the conformed Time.day_part
-- =============================================================================
WITH mta AS (
    SELECT t.day_part, MIN(t.time_key) AS sort_key,
           SUM(e.crz_entries) / COUNT(DISTINCT e.date_key) AS mta_tlc_entries_per_day
    FROM fact_crz_entry AS e
    JOIN dim_date          AS d ON d.date_key = e.date_key
    JOIN dim_time          AS t ON t.time_key = e.time_key
    JOIN dim_vehicle_class AS v ON v.vehicle_class_key = e.vehicle_class_key
    WHERE v.class_group = 'TLC'                                          -- C1 dice: TLC vehicles
      AND d.is_weekend = FALSE AND d.is_holiday = FALSE                  -- C1 dice: weekdays
    GROUP BY t.day_part                                                  -- C2 roll-up: bucket -> day part
),
trips AS (
    SELECT t.day_part,
           COUNT(*) * 50 / COUNT(DISTINCT f.pickup_date_key) AS est_trips_entering_per_day
    FROM fact_trip AS f
    JOIN dim_date AS d  ON d.date_key = f.pickup_date_key
    JOIN dim_time AS t  ON t.time_key = f.pickup_time_key
    JOIN dim_zone AS pz ON pz.zone_key = f.pu_zone_key
    JOIN dim_zone AS dz ON dz.zone_key = f.do_zone_key
    WHERE d.toll_phase = 'Post-toll'                                    -- C3 dice: post-toll phase
      AND d.is_weekend = FALSE AND d.is_holiday = FALSE                  -- C3 dice: weekdays
      AND pz.in_crz = FALSE AND dz.in_crz = TRUE                         -- C3 dice: trips entering the CRZ
    GROUP BY t.day_part                                                  -- C3 roll-up: bucket -> day part
)
SELECT m.day_part,
       ROUND(m.mta_tlc_entries_per_day)                               AS mta_tlc_entries_per_day,
       ROUND(tr.est_trips_entering_per_day)                           AS est_trips_entering_per_day,
       ROUND(tr.est_trips_entering_per_day / m.mta_tlc_entries_per_day, 2) AS trips_per_entry
FROM mta AS m
JOIN trips AS tr ON tr.day_part = m.day_part                             -- C4 drill-across on conformed dim_time
ORDER BY m.sort_key;
