-- ============================================================================
-- 04 — Competitive density: how many trials chased the same patients?
-- ============================================================================
-- THE IDEA
--
-- Feasibility assessments evaluate a site in isolation: how many trials has it
-- run, how fast did it recruit. But a site's recruitment is not a property of
-- the site alone. If four other trials in the same indication are open at that
-- hospital simultaneously, they are competing for one finite patient pool.
--
-- That competition is computable from registry data and almost never measured,
-- because it needs a temporal self-join rather than a group-by: two trials
-- compete only if they share a site, share an indication, AND their recruitment
-- windows overlap.
--
-- Overlap condition for intervals [a_start, a_end] and [b_start, b_end]:
--     a_start <= b_end  AND  a_end >= b_start
--
-- Interval length is used as the weight, so a trial that overlapped for two
-- months counts far less than one that overlapped for three years.
-- ============================================================================

CREATE OR REPLACE VIEW trial_window AS
SELECT
    nct_id,
    start_date,
    -- Recruitment pressure ends at primary completion where known: that is when
    -- the trial stops needing patients, even if follow-up continues for years.
    COALESCE(primary_completion_date, completion_date) AS end_date
FROM trial
WHERE start_date IS NOT NULL
  AND COALESCE(primary_completion_date, completion_date) IS NOT NULL
  AND COALESCE(primary_completion_date, completion_date) > start_date;


CREATE OR REPLACE VIEW competitive_overlap AS
SELECT
    ts.site_id,
    ts.nct_id                                             AS focal_trial,
    other.nct_id                                          AS competing_trial,
    ti.indication_id,
    -- Months of genuine overlap, not months of coexistence.
    DATEDIFF('month',
             GREATEST(w.start_date, ow.start_date),
             LEAST(w.end_date, ow.end_date))              AS overlap_months
FROM trial_site       ts
JOIN trial_window     w   ON w.nct_id  = ts.nct_id
JOIN trial_indication ti  ON ti.nct_id = ts.nct_id
-- Same indication, different trial, same site
JOIN trial_indication oti ON oti.indication_id = ti.indication_id
                         AND oti.nct_id <> ts.nct_id
JOIN trial_site       other ON other.nct_id = oti.nct_id
                           AND other.site_id = ts.site_id
JOIN trial_window     ow  ON ow.nct_id = other.nct_id
-- The overlap predicate
WHERE ow.start_date <= w.end_date
  AND ow.end_date   >= w.start_date;


-- Per focal trial and site: how crowded was it?
CREATE OR REPLACE VIEW trial_site_competition AS
SELECT
    site_id,
    focal_trial,
    COUNT(DISTINCT competing_trial)                       AS competing_trials,
    SUM(overlap_months)                                   AS total_overlap_months,
    ROUND(AVG(overlap_months), 1)                         AS avg_overlap_months
FROM competitive_overlap
WHERE overlap_months > 0
GROUP BY site_id, focal_trial;


-- ============================================================================
-- Does competition actually predict worse outcomes?
-- ============================================================================
-- The point of the measure. If crowding is unrelated to whether a trial
-- completes, it is a curiosity. If it tracks with slipping the target date, it
-- belongs in a feasibility model.
WITH per_trial AS (
    SELECT
        c.focal_trial                                     AS nct_id,
        -- Peak crowding across the trial's own sites: the bottleneck site is
        -- what constrains it, not the average one.
        MAX(c.competing_trials)                           AS peak_competing,
        ROUND(AVG(c.competing_trials), 1)                 AS avg_competing
    FROM trial_site_competition c
    GROUP BY c.focal_trial
),
labelled AS (
    SELECT
        p.nct_id,
        p.peak_competing,
        t.overall_status,
        t.enrollment,
        tsc.site_count,
        CASE
            WHEN p.peak_competing = 0            THEN '0 competing'
            WHEN p.peak_competing BETWEEN 1 AND 3   THEN '1-3'
            WHEN p.peak_competing BETWEEN 4 AND 10  THEN '4-10'
            WHEN p.peak_competing BETWEEN 11 AND 30 THEN '11-30'
            ELSE '30+'
        END                                               AS competition_band,
        -- Did the trial blow through the date it set for itself?
        CASE WHEN t.overall_status IN ('TERMINATED','WITHDRAWN','SUSPENDED')
             THEN 1 ELSE 0 END                            AS stopped_early
    FROM per_trial p
    JOIN trial t             ON t.nct_id = p.nct_id
    JOIN trial_site_counts tsc ON tsc.nct_id = p.nct_id
)
SELECT
    competition_band,
    COUNT(*)                                              AS trials,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1)    AS pct_of_trials,
    MEDIAN(site_count)                                    AS median_sites,
    MEDIAN(enrollment)                                    AS median_enrollment,
    SUM(stopped_early)                                    AS stopped_early,
    ROUND(100.0 * SUM(stopped_early) / COUNT(*), 1)       AS pct_stopped_early,
    ROUND(100.0 * COUNT(*) FILTER (WHERE overall_status = 'COMPLETED')
          / COUNT(*), 1)                                  AS pct_completed
FROM labelled
GROUP BY competition_band
ORDER BY MIN(peak_competing);


-- ============================================================================
-- The unstratified comparison above is confounded, and reads as a null result.
--
-- median_sites climbs 1 -> 2 -> 3 -> 5 across the competition bands, because a
-- trial open at more hospitals is mechanically exposed to more competing trials.
-- But more sites also means more recruiting capacity. The two effects move in
-- opposite directions and cancel, so the raw comparison shows nothing.
--
-- Competition has to be measured against trials of the SAME size. Below,
-- trials are stratified by site count, and competition is expressed per site
-- so it is comparable across strata.
-- ============================================================================
WITH per_trial AS (
    SELECT
        focal_trial                                       AS nct_id,
        MAX(competing_trials)                             AS peak_competing,
        SUM(competing_trials)                             AS total_competing
    FROM trial_site_competition
    GROUP BY focal_trial
),
enriched AS (
    SELECT
        p.nct_id,
        tsc.site_count,
        p.peak_competing,
        -- Competing trials per site: normalises away the mechanical effect of
        -- simply being open in more places.
        p.total_competing * 1.0 / tsc.site_count           AS competing_per_site,
        t.overall_status,
        t.enrollment,
        CASE WHEN t.overall_status IN ('TERMINATED','WITHDRAWN','SUSPENDED')
             THEN 1 ELSE 0 END                            AS stopped_early,
        CASE
            WHEN tsc.site_count = 1              THEN '1 site'
            WHEN tsc.site_count BETWEEN 2 AND 5  THEN '2-5 sites'
            WHEN tsc.site_count BETWEEN 6 AND 20 THEN '6-20 sites'
            ELSE '21+ sites'
        END                                               AS size_stratum
    FROM per_trial p
    JOIN trial              t   ON t.nct_id   = p.nct_id
    JOIN trial_site_counts  tsc ON tsc.nct_id = p.nct_id
    WHERE t.overall_status IN
          ('COMPLETED','TERMINATED','WITHDRAWN','SUSPENDED')   -- resolved only
),
-- Split each stratum at its own median competition, so "high" means high
-- relative to trials of comparable size rather than in absolute terms.
with_median AS (
    SELECT *,
           MEDIAN(competing_per_site) OVER (PARTITION BY size_stratum)
                                                          AS stratum_median
    FROM enriched
)
SELECT
    size_stratum,
    CASE WHEN competing_per_site > stratum_median
         THEN 'high competition' ELSE 'low competition' END AS competition_level,
    COUNT(*)                                              AS trials,
    ROUND(MEDIAN(competing_per_site), 1)                  AS median_competing_per_site,
    MEDIAN(enrollment)                                    AS median_enrollment,
    SUM(stopped_early)                                    AS stopped_early,
    ROUND(100.0 * SUM(stopped_early) / COUNT(*), 1)       AS pct_stopped_early
FROM with_median
GROUP BY size_stratum, competition_level
ORDER BY MIN(site_count), competition_level DESC;
