-- ============================================================================
-- 03 — Site productivity, estimated only where attribution is honest
-- ============================================================================
-- THE CENTRAL DATA PROBLEM
--
-- ClinicalTrials.gov publishes total enrollment per trial. It does not publish
-- enrollment per site. For a 200-site trial recruiting 800 patients, nothing
-- says whether one site enrolled 400 and the rest enrolled two.
--
-- The usual workaround, total / site_count, assumes even distribution. That is
-- known to be false — recruitment is heavily skewed and roughly a third of
-- sites in large trials enroll zero or one patient — and it would make every
-- site in a mega-trial look identically productive.
--
-- Instead, productivity is derived ONLY where attribution error is bounded:
--
--   1 site    -> exact. Trial enrollment IS site enrollment.  weight 1.00
--   2 sites   -> error at most 2x.                             weight 0.60
--   3 sites   -> error at most 3x.                             weight 0.40
--   4+ sites  -> excluded from productivity entirely.
--
-- Large trials still inform experience and reliability further down, where site
-- count does not distort the measure.
--
-- TWO REGISTRY ARTEFACTS THAT MUST BE EXCLUDED FIRST
--
-- 1. Placeholder sites. Sponsors frequently register a location as 'Novartis
--    Investigative Site' or 'Research Site' rather than naming the hospital.
--    These are not institutions and cannot be ranked; left in, they dominate
--    the leaderboard because one placeholder absorbs many trials.
--
-- 2. Implausible rates. A trial enrolling 10,000 patients while listing one
--    location is a registry omission, not a superhuman site. An oncology site
--    realistically recruits single digits of patients per month; the ceiling
--    below is set at 30/month, well above any real site, to remove only the
--    physically impossible.
-- ============================================================================

CREATE OR REPLACE VIEW trial_site_counts AS
SELECT nct_id, COUNT(*) AS site_count
FROM trial_site
GROUP BY nct_id;


-- Named, rankable institutions only.
CREATE OR REPLACE VIEW real_site AS
SELECT *
FROM site
WHERE facility_key <> ''
  AND NOT regexp_matches(lower(facility),
        'investigat|research site|clinical site|trial site|study site'
        '|site number|site [0-9]|local institution|^site\b|recruiting site'
        '|for additional information|refer to|contact')
  -- Pharmaceutical companies listing themselves as the site.
  AND NOT regexp_matches(lower(facility),
        '^(novartis|pfizer|astrazeneca|merck|roche|genentech|sanofi|bayer'
        '|glaxosmithkline|gsk|bristol|amgen|abbvie|eli lilly|lilly|takeda'
        '|janssen|boehringer|novo nordisk|regeneron|gilead|moderna'
        '|cardinal health|iqvia|parexel|syneos)\b');


CREATE OR REPLACE VIEW productivity_input AS
SELECT
    ts.site_id,
    t.nct_id,
    t.phase,
    t.enrollment,
    tsc.site_count,
    t.enrollment * 1.0 / tsc.site_count                     AS est_patients,
    CASE tsc.site_count WHEN 1 THEN 1.00
                        WHEN 2 THEN 0.60
                        WHEN 3 THEN 0.40 END                AS weight,
    DATEDIFF('month', t.start_date, t.completion_date)       AS duration_months,
    (t.enrollment * 1.0 / tsc.site_count)
      / DATEDIFF('month', t.start_date, t.completion_date)   AS patients_per_month
FROM trial_site ts
JOIN real_site           s   ON s.site_id  = ts.site_id
JOIN trial               t   ON t.nct_id   = ts.nct_id
JOIN trial_site_counts   tsc ON tsc.nct_id = ts.nct_id
WHERE t.overall_status = 'COMPLETED'
  AND t.enrollment IS NOT NULL
  AND t.enrollment BETWEEN 1 AND 20000
  AND tsc.site_count <= 3
  AND t.start_date IS NOT NULL
  AND t.completion_date IS NOT NULL
  AND DATEDIFF('month', t.start_date, t.completion_date) BETWEEN 3 AND 240;


CREATE OR REPLACE VIEW site_productivity AS
SELECT
    site_id,
    COUNT(*)                                                AS attributable_trials,
    SUM(weight)                                             AS effective_n,
    ROUND(SUM(est_patients * weight) / SUM(weight), 1)       AS wtd_patients_per_trial,
    ROUND(SUM(patients_per_month * weight) / SUM(weight), 2) AS wtd_patients_per_month,
    ROUND(AVG(duration_months), 1)                           AS avg_duration_months
FROM productivity_input
WHERE patients_per_month <= 30       -- plausibility ceiling; see header
GROUP BY site_id;


-- ---------------------------------------------------------------------------
-- Diagnostic: what each exclusion actually costs. Filters that are not
-- measured are filters that cannot be defended.
-- ---------------------------------------------------------------------------
SELECT
    'all trial-site pairs'                                       AS stage,
    (SELECT COUNT(*) FROM trial_site)                            AS rows
UNION ALL SELECT 'named (non-placeholder) sites',
    (SELECT COUNT(*) FROM trial_site ts JOIN real_site s USING (site_id))
UNION ALL SELECT 'completed + enrollment + dates + <=3 sites',
    (SELECT COUNT(*) FROM productivity_input)
UNION ALL SELECT 'passing plausibility ceiling (<=30 pts/month)',
    (SELECT COUNT(*) FROM productivity_input WHERE patients_per_month <= 30)
UNION ALL SELECT 'distinct sites with any evidence',
    (SELECT COUNT(*) FROM site_productivity)
UNION ALL SELECT 'sites with effective_n >= 3',
    (SELECT COUNT(*) FROM site_productivity WHERE effective_n >= 3);


-- ---------------------------------------------------------------------------
-- The leaderboard: recruitment RATE, not lifetime volume. A site enrolling
-- 4 patients a month is more useful to a sponsor than one that enrolled 200
-- over a decade.
-- ---------------------------------------------------------------------------
SELECT
    s.facility,
    s.city,
    s.country,
    p.attributable_trials,
    ROUND(p.effective_n, 1)                                 AS effective_n,
    p.wtd_patients_per_trial,
    p.wtd_patients_per_month,
    p.avg_duration_months,
    RANK() OVER (ORDER BY p.wtd_patients_per_month DESC)     AS rate_rank
FROM site_productivity p
JOIN real_site s USING (site_id)
WHERE p.effective_n >= 3
ORDER BY p.wtd_patients_per_month DESC
LIMIT 20;
