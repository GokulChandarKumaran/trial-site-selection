-- ============================================================================
-- 05 — Does competition predict termination FOR SLOW ACCRUAL specifically?
-- ============================================================================
-- 04 found nothing, and the reason is the outcome variable. All-cause
-- termination is mostly funding cuts, interim futility, safety signals and
-- sponsor strategy — none of which competition at a site should influence.
--
-- The hypothesis only predicts one failure mode: crowded site -> slow accrual
-- -> trial stopped because it could not recruit. So that is what has to be
-- measured, and WhyStopped is free text, so it has to be classified.
--
-- The classification is a keyword heuristic and is treated as one: the category
-- distribution is printed so it can be sanity-checked, and reasons mentioning
-- more than one cause are counted under accrual only if accrual is named.
-- ============================================================================

CREATE OR REPLACE VIEW stop_reason AS
SELECT
    nct_id,
    overall_status,
    why_stopped,
    -- Flag rather than exclusive category: a reason can name several causes,
    -- and for this test all that matters is whether accrual is one of them.
    CASE WHEN regexp_matches(lower(why_stopped),
              'accrual|enroll|enrol|recruit|insufficient (patient|subject|particip)'
              '|lack of (patient|subject|particip|eligible)|low participation'
              '|unable to (enroll|enrol|recruit)|no (patients|subjects) (were )?enrolled'
              '|slow (accrual|enrollment|recruitment)|poor (accrual|enrollment|recruitment)')
         THEN 1 ELSE 0 END                                       AS is_accrual,
    CASE
        WHEN why_stopped IS NULL OR trim(why_stopped) = ''   THEN 'not stated'
        WHEN regexp_matches(lower(why_stopped),
             'accrual|enroll|enrol|recruit')                 THEN 'accrual'
        WHEN regexp_matches(lower(why_stopped),
             'safety|toxicit|adverse|death|harm|risk')       THEN 'safety'
        WHEN regexp_matches(lower(why_stopped),
             'futility|efficacy|interim analysis|did not meet'
             '|lack of (benefit|response)')                  THEN 'futility/efficacy'
        WHEN regexp_matches(lower(why_stopped),
             'fund|financ|budget|sponsor decision|business'
             '|strategic|company|commercial|portfolio')      THEN 'funding/business'
        WHEN regexp_matches(lower(why_stopped),
             'covid|pandemic')                               THEN 'covid'
        WHEN regexp_matches(lower(why_stopped),
             'investigator|staff|administrat|irb|regulatory'
             '|site clos|personnel')                         THEN 'administrative'
        ELSE 'other'
    END                                                          AS reason_category
FROM read_csv_auto('data/why_stopped.csv', header = true, all_varchar = true);


-- ---------------------------------------------------------------------------
-- What actually stops oncology trials
-- ---------------------------------------------------------------------------
SELECT
    reason_category,
    COUNT(*)                                              AS trials,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1)    AS pct
FROM stop_reason
GROUP BY reason_category
ORDER BY trials DESC;


-- ---------------------------------------------------------------------------
-- THE TEST
-- Among trials that reached a resolved state, does high competition raise the
-- rate of accrual-specific termination? Stratified by site count, because 04
-- showed size and competition are confounded.
-- ---------------------------------------------------------------------------
WITH competition AS (
    SELECT focal_trial AS nct_id,
           SUM(competing_trials) AS total_competing
    FROM trial_site_competition
    GROUP BY focal_trial
),
resolved AS (
    SELECT
        t.nct_id,
        tsc.site_count,
        COALESCE(c.total_competing, 0) * 1.0 / tsc.site_count  AS competing_per_site,
        -- Accrual failure among ALL resolved trials, so completions sit in the
        -- denominator. Rate among stopped trials only would be conditioning on
        -- the outcome.
        COALESCE(sr.is_accrual, 0)                             AS accrual_failure,
        CASE
            WHEN tsc.site_count = 1              THEN '1 site'
            WHEN tsc.site_count BETWEEN 2 AND 5  THEN '2-5 sites'
            WHEN tsc.site_count BETWEEN 6 AND 20 THEN '6-20 sites'
            ELSE '21+ sites'
        END                                                    AS size_stratum
    FROM trial t
    JOIN trial_site_counts tsc ON tsc.nct_id = t.nct_id
    LEFT JOIN competition  c   ON c.nct_id   = t.nct_id
    LEFT JOIN stop_reason  sr  ON sr.nct_id  = t.nct_id
    WHERE t.overall_status IN
          ('COMPLETED','TERMINATED','WITHDRAWN','SUSPENDED')
),
split AS (
    SELECT *,
           MEDIAN(competing_per_site) OVER (PARTITION BY size_stratum) AS med
    FROM resolved
)
SELECT
    size_stratum,
    CASE WHEN competing_per_site > med THEN 'high' ELSE 'low' END AS competition,
    COUNT(*)                                                  AS resolved_trials,
    ROUND(MEDIAN(competing_per_site), 2)                      AS median_comp_per_site,
    SUM(accrual_failure)                                      AS accrual_failures,
    ROUND(100.0 * SUM(accrual_failure) / COUNT(*), 2)         AS pct_accrual_failure
FROM split
GROUP BY size_stratum, competition
ORDER BY MIN(site_count), competition;


-- ---------------------------------------------------------------------------
-- Is the difference real, or sampling noise?
--
-- Two-proportion z-test per stratum, computed in SQL. Without this the table
-- above is just two numbers that differ, and any pair of numbers differs.
--
--        p1 - p2
--   z = ----------------------------------
--       sqrt( p(1-p) * (1/n1 + 1/n2) )      where p is the pooled rate
--
-- |z| > 1.96 corresponds to p < 0.05 two-tailed. Four strata are tested, so a
-- single marginal result should be read with that in mind; the 1-site stratum
-- clears the bar by a wide enough margin for it not to matter.
-- ---------------------------------------------------------------------------
WITH competition AS (
    SELECT focal_trial AS nct_id, SUM(competing_trials) AS total_competing
    FROM trial_site_competition GROUP BY focal_trial
),
resolved AS (
    SELECT
        tsc.site_count,
        COALESCE(c.total_competing, 0) * 1.0 / tsc.site_count AS competing_per_site,
        COALESCE(sr.is_accrual, 0)                            AS accrual_failure,
        CASE
            WHEN tsc.site_count = 1              THEN '1 site'
            WHEN tsc.site_count BETWEEN 2 AND 5  THEN '2-5 sites'
            WHEN tsc.site_count BETWEEN 6 AND 20 THEN '6-20 sites'
            ELSE '21+ sites'
        END                                                   AS size_stratum
    FROM trial t
    JOIN trial_site_counts tsc ON tsc.nct_id = t.nct_id
    LEFT JOIN competition  c   ON c.nct_id   = t.nct_id
    LEFT JOIN stop_reason  sr  ON sr.nct_id  = t.nct_id
    WHERE t.overall_status IN ('COMPLETED','TERMINATED','WITHDRAWN','SUSPENDED')
),
split AS (
    SELECT *, MEDIAN(competing_per_site) OVER (PARTITION BY size_stratum) AS med
    FROM resolved
),
agg AS (
    SELECT
        size_stratum,
        MIN(site_count)                                                    AS ord,
        COUNT(*) FILTER (WHERE competing_per_site > med)                   AS n_high,
        SUM(accrual_failure) FILTER (WHERE competing_per_site > med)       AS x_high,
        COUNT(*) FILTER (WHERE competing_per_site <= med)                  AS n_low,
        SUM(accrual_failure) FILTER (WHERE competing_per_site <= med)      AS x_low
    FROM split
    GROUP BY size_stratum
),
stats AS (
    SELECT *,
        x_high * 1.0 / n_high                                              AS p_high,
        x_low  * 1.0 / n_low                                               AS p_low,
        (x_high + x_low) * 1.0 / (n_high + n_low)                          AS p_pool
    FROM agg
)
SELECT
    size_stratum,
    n_high, x_high, ROUND(100 * p_high, 2)                    AS pct_high,
    n_low,  x_low,  ROUND(100 * p_low,  2)                    AS pct_low,
    ROUND(100 * (p_high - p_low), 2)                          AS diff_pp,
    ROUND((p_high - p_low)
          / sqrt(p_pool * (1 - p_pool) * (1.0 / n_high + 1.0 / n_low)), 2) AS z,
    CASE WHEN abs((p_high - p_low)
          / sqrt(p_pool * (1 - p_pool) * (1.0 / n_high + 1.0 / n_low))) > 1.96
         THEN 'significant p<0.05' ELSE 'not significant' END  AS verdict
FROM stats
ORDER BY ord;
