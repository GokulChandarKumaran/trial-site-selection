-- ============================================================================
-- 06 — Site recommendation for a planned trial
-- ============================================================================
-- Everything above feeds this. Given an indication, rank candidate institutions
-- on evidence rather than reputation.
--
-- Three components, each earned earlier:
--   productivity  (03) recruitment rate, from trials where attribution is sound
--   experience    (--) trials run in this indication, any size
--   crowding      (04) competing trials that overlapped at that site
--
-- The weighting is a judgement, not a fitted model — there is no labelled
-- "good site" outcome to train against, so pretending otherwise would be
-- dishonest. It is exposed as constants at the top so it can be argued with.
--
-- Parameterise by editing :indication below, or bind it from an application.
-- ============================================================================

-- ---- inputs ----------------------------------------------------------------
CREATE OR REPLACE TEMP VIEW params AS
SELECT
    'breast cancer'  AS indication_pattern,   -- matched against indication.name_key
    'United States'  AS country_filter,       -- '' for worldwide
    0.50             AS w_rate,               -- weight: recruitment rate
    0.30             AS w_experience,         -- weight: indication experience
    0.20             AS w_uncrowded;          -- weight: low competition


-- ---- candidate sites in this indication ------------------------------------
CREATE OR REPLACE TEMP VIEW candidates AS
SELECT
    ts.site_id,
    COUNT(DISTINCT t.nct_id)                                   AS indication_trials,
    COUNT(DISTINCT t.nct_id) FILTER (
        WHERE t.overall_status = 'COMPLETED')                  AS completed_trials,
    COUNT(DISTINCT t.nct_id) FILTER (
        WHERE t.start_date >= CURRENT_DATE - INTERVAL 5 YEAR)  AS recent_trials,
    MAX(t.start_date)                                          AS last_trial_start
FROM trial_site       ts
JOIN real_site        s   ON s.site_id = ts.site_id
JOIN trial            t   ON t.nct_id  = ts.nct_id
JOIN trial_indication ti  ON ti.nct_id = t.nct_id
JOIN indication       i   ON i.indication_id = ti.indication_id
CROSS JOIN params p
WHERE i.name_key LIKE '%' || p.indication_pattern || '%'
  AND (p.country_filter = '' OR s.country = p.country_filter)
GROUP BY ts.site_id;


-- ---- current crowding at each candidate ------------------------------------
-- Only trials still recruiting matter for a trial being planned now; a
-- competitor that closed in 2015 is not competing for tomorrow's patients.
CREATE OR REPLACE TEMP VIEW current_crowding AS
SELECT
    ts.site_id,
    COUNT(DISTINCT t.nct_id)                                   AS open_competing_trials
FROM trial_site       ts
JOIN trial            t   ON t.nct_id  = ts.nct_id
JOIN trial_indication ti  ON ti.nct_id = t.nct_id
JOIN indication       i   ON i.indication_id = ti.indication_id
CROSS JOIN params p
WHERE i.name_key LIKE '%' || p.indication_pattern || '%'
  AND t.overall_status IN ('RECRUITING', 'NOT_YET_RECRUITING',
                           'ENROLLING_BY_INVITATION')
GROUP BY ts.site_id;


-- ---- score and rank --------------------------------------------------------
WITH joined AS (
    SELECT
        s.facility,
        s.city,
        s.state,
        s.country,
        c.indication_trials,
        c.completed_trials,
        c.recent_trials,
        c.last_trial_start,
        COALESCE(pr.wtd_patients_per_month, 0)                 AS patients_per_month,
        COALESCE(pr.effective_n, 0)                            AS evidence_n,
        COALESCE(cc.open_competing_trials, 0)                  AS open_competing
    FROM candidates c
    JOIN real_site         s  ON s.site_id  = c.site_id
    LEFT JOIN site_productivity pr ON pr.site_id = c.site_id
    LEFT JOIN current_crowding  cc ON cc.site_id = c.site_id
    WHERE c.indication_trials >= 3            -- some track record required
),
-- Min-max normalise each component to 0-1 so the weights mean what they say.
normed AS (
    SELECT *,
        (patients_per_month - MIN(patients_per_month) OVER ())
            / NULLIF(MAX(patients_per_month) OVER ()
                     - MIN(patients_per_month) OVER (), 0)      AS n_rate,
        (indication_trials - MIN(indication_trials) OVER ())
            / NULLIF(MAX(indication_trials) OVER ()
                     - MIN(indication_trials) OVER (), 0)       AS n_experience,
        -- Inverted: fewer open competitors scores higher.
        1 - (open_competing - MIN(open_competing) OVER ())
            / NULLIF(MAX(open_competing) OVER ()
                     - MIN(open_competing) OVER (), 0)          AS n_uncrowded
    FROM joined
)
SELECT
    facility,
    city,
    COALESCE(state, country)                                    AS location,
    indication_trials,
    completed_trials,
    recent_trials,
    patients_per_month,
    ROUND(evidence_n, 1)                                        AS evidence_n,
    open_competing,
    ROUND(100 * (p.w_rate       * COALESCE(n_rate, 0)
               + p.w_experience * COALESCE(n_experience, 0)
               + p.w_uncrowded  * COALESCE(n_uncrowded, 0)), 1) AS score,
    -- The finding from 05 turned into an operational warning: crowding is only
    -- shown to raise accrual-failure risk where a trial has no other site.
    CASE WHEN open_competing >= 5
         THEN 'crowded — risky as a single-site trial'
         WHEN open_competing >= 2 THEN 'some competition'
         ELSE 'clear' END                                       AS competition_flag
FROM normed
CROSS JOIN params p
ORDER BY score DESC
LIMIT 25;
