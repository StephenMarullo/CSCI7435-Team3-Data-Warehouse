-- Team 3, CSCI 7435 Milestone 2: OLAP queries for MySQL 8
-- All queries run on the warehouse tables in team3_dw.
-- TLC trips are a fixed-seed 2% sample, so est_trips = sampled trips x 50. Ratios need no scaling.
-- Fare per mile is SUM(fare) / SUM(distance) and is calculated here, not stored.
USE team3_dw;

-- Q1  ROLL-UP  (Date hierarchy: day -> month -> quarter -> year)
-- Business question 1: How did trip volume and fare per mile for trips
--   ending inside the Congestion Relief Zone change from Jan-Jun 2024 to
--   Jan-Jun 2025, by month and by quarter?
-- OLAP operation: roll-up along dim_date, aggregating day-level facts to
--   month, then quarter, then year (WITH ROLLUP adds the subtotal rows).
SELECT IF(GROUPING(d.year_num), 'ALL YEARS', d.year_num)                AS year,
       IF(GROUPING(d.quarter_label), '-- year total', d.quarter_label)   AS quarter,
       IF(GROUPING(d.month_label), '-- quarter total', d.month_label)    AS month,
       COUNT(*)                                              AS sampled_trips,
       COUNT(*) * 50                                         AS est_trips,
       ROUND(SUM(f.fare_amount) / NULLIF(SUM(f.trip_distance_mi), 0), 2) AS fare_per_mile
FROM fact_trip AS f
JOIN dim_date  AS d  ON d.date_key = f.pickup_date_key
JOIN dim_zone  AS dz ON dz.zone_key = f.do_zone_key
WHERE dz.in_crz = TRUE
GROUP BY d.year_num, d.quarter_label, d.month_label WITH ROLLUP;

-- Q2  DRILL-DOWN  (Service hierarchy: category -> service type -> provider)
-- Business question 3: Did the taxi vs. high-volume FHV mode mix for trips
--   into the CRZ change after the toll?
-- OLAP operation: drill-down along dim_service. Q2a shows the coarse level
--   (service category: Taxi vs For-Hire Vehicle); Q2b drills down two
--   levels to service type and provider (Yellow, Green, Uber, Lyft).
--   Pre- and post-toll shares of trips into the CRZ are shown side by side.
-- Q2a  starting level: service category
WITH crz AS (
    SELECT s.service_category, s.service_type, s.provider_name, d.toll_period
    FROM fact_trip   AS f
    JOIN dim_date    AS d  ON d.date_key = f.pickup_date_key
    JOIN dim_zone    AS dz ON dz.zone_key = f.do_zone_key
    JOIN dim_service AS s  ON s.service_key = f.service_key
    WHERE dz.in_crz = TRUE
)
SELECT service_category,
       SUM(toll_period = 'Pre-toll')  * 50                                       AS est_trips_pre,
       SUM(toll_period = 'Post-toll') * 50                                       AS est_trips_post,
       ROUND(100 * SUM(toll_period = 'Pre-toll')
             / SUM(SUM(toll_period = 'Pre-toll'))  OVER (), 2)                   AS pct_share_pre,
       ROUND(100 * SUM(toll_period = 'Post-toll')
             / SUM(SUM(toll_period = 'Post-toll')) OVER (), 2)                   AS pct_share_post
FROM crz
GROUP BY service_category
ORDER BY service_category;

-- Q2b  drilled down: service category -> service type -> provider
WITH crz AS (
    SELECT s.service_category, s.service_type, s.provider_name, d.toll_period
    FROM fact_trip   AS f
    JOIN dim_date    AS d  ON d.date_key = f.pickup_date_key
    JOIN dim_zone    AS dz ON dz.zone_key = f.do_zone_key
    JOIN dim_service AS s  ON s.service_key = f.service_key
    WHERE dz.in_crz = TRUE
)
SELECT service_category,
       service_type,
       provider_name,
       SUM(toll_period = 'Pre-toll')  * 50                                       AS est_trips_pre,
       SUM(toll_period = 'Post-toll') * 50                                       AS est_trips_post,
       ROUND(100 * SUM(toll_period = 'Pre-toll')
             / SUM(SUM(toll_period = 'Pre-toll'))  OVER (), 2)                   AS pct_share_pre,
       ROUND(100 * SUM(toll_period = 'Post-toll')
             / SUM(SUM(toll_period = 'Post-toll')) OVER (), 2)                   AS pct_share_post
FROM crz
GROUP BY service_category, service_type, provider_name
ORDER BY service_category, service_type, provider_name;

-- Q3  SLICE  (fix one value of one dimension: dim_date.toll_period = 'Post-toll')
-- Business question 2: After the toll, what share of trip revenue is the
--   new congestion fee, by borough of origin?
-- OLAP operation: slice the cube on toll_period = 'Post-toll', then view
--   the remaining sub-cube by pickup borough.
-- This is the query shown in the recorded demo in the presentation.
SELECT pz.borough                                            AS pickup_borough,
       COUNT(*) * 50                                         AS est_trips,
       ROUND(SUM(f.cbd_congestion_fee) * 50, 0)              AS est_cbd_fee_revenue,
       ROUND(SUM(f.total_amount) * 50, 0)                    AS est_total_revenue,
       ROUND(100 * SUM(f.cbd_congestion_fee) / NULLIF(SUM(f.total_amount), 0), 2) AS cbd_fee_pct_of_revenue
FROM fact_trip AS f
JOIN dim_date  AS d  ON d.date_key = f.pickup_date_key
JOIN dim_zone  AS pz ON pz.zone_key = f.pu_zone_key
WHERE d.toll_period = 'Post-toll'
GROUP BY pz.borough
ORDER BY cbd_fee_pct_of_revenue DESC;

-- Q4  DICE  (select on three dimensions: Date, Time, Dropoff Zone)
-- Business question 4: On weekday PM-peak hours, how did fare per mile
--   for trips into the CRZ compare by service type, Q1 2024 vs Q1 2025?
-- OLAP operation: dice the cube with
--   dim_date.quarter_label IN ('2024-Q1','2025-Q1') AND dim_date.is_weekend = FALSE,
--   dim_time.day_part = 'PM Peak', dim_zone(dropoff).in_crz = TRUE.
SELECT s.service_type,
       d.quarter_label                                       AS quarter,
       COUNT(*) * 50                                         AS est_trips,
       ROUND(SUM(f.fare_amount) / NULLIF(SUM(f.trip_distance_mi), 0), 2)  AS fare_per_mile,
       ROUND(AVG(f.trip_duration_sec) / 60, 1)               AS avg_minutes
FROM fact_trip   AS f
JOIN dim_date    AS d  ON d.date_key = f.pickup_date_key
JOIN dim_time    AS t  ON t.time_key = f.pickup_time_key
JOIN dim_zone    AS dz ON dz.zone_key = f.do_zone_key
JOIN dim_service AS s  ON s.service_key = f.service_key
WHERE d.quarter_label IN ('2024-Q1', '2025-Q1')
  AND d.is_weekend = FALSE
  AND t.day_part = 'PM Peak'
  AND dz.in_crz = TRUE
GROUP BY s.service_type, d.quarter_label
ORDER BY s.service_type, d.quarter_label;

-- Q5  DRILL-ACROSS  (optional extra; two fact tables joined through the
--     conformed dim_date)
-- Business question 5: How do MTA "TLC Taxi/FHV" entries into the CRZ track
--   TLC trips that end in the CRZ, by month?
-- OLAP operation: aggregate each fact table separately to the same
--   conformed level (dim_date month), then join the two result sets.
--   The facts are never joined row to row (different grains).
WITH tlc AS (
    SELECT d.month_label, COUNT(*) * 50 AS est_tlc_trips_into_crz
    FROM fact_trip AS f
    JOIN dim_date  AS d  ON d.date_key = f.pickup_date_key
    JOIN dim_zone  AS dz ON dz.zone_key = f.do_zone_key
    JOIN dim_zone  AS pz ON pz.zone_key = f.pu_zone_key
    WHERE dz.in_crz = TRUE AND pz.in_crz = FALSE AND d.toll_period = 'Post-toll'
    GROUP BY d.month_label
),
mta AS (
    SELECT d.month_label, SUM(e.crz_entries) AS mta_tlc_class_entries
    FROM fact_crz_entry    AS e
    JOIN dim_date          AS d ON d.date_key = e.date_key
    JOIN dim_vehicle_class AS v ON v.vehicle_class_key = e.vehicle_class_key
    WHERE v.class_group = 'TLC'
    GROUP BY d.month_label
)
SELECT m.month_label                                         AS month,
       m.mta_tlc_class_entries,
       t.est_tlc_trips_into_crz,
       ROUND(t.est_tlc_trips_into_crz / NULLIF(m.mta_tlc_class_entries, 0), 2) AS tlc_trips_per_mta_entry
FROM mta AS m
LEFT JOIN tlc AS t ON t.month_label = m.month_label
ORDER BY m.month_label;
