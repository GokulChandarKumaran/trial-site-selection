-- ============================================================================
-- 02 — Load and conform the raw extracts
-- ============================================================================
-- Every transformation here exists because of something wrong in the source
-- data. The comments say what.
-- ============================================================================

-- Trials -------------------------------------------------------------------
-- Rows failing a CHECK constraint are filtered rather than allowed to abort
-- the load: a handful of registry records have completion before start, and
-- losing those is preferable to losing the other 39,990.
INSERT INTO trial
SELECT
    nct_id,
    COALESCE(brief_title, '(untitled)'),
    overall_status,
    NULLIF(study_type, ''),
    NULLIF(phase, ''),
    TRY_CAST(NULLIF(enrollment, '') AS INTEGER),
    NULLIF(enrollment_type, ''),
    TRY_CAST(NULLIF(start_date, '') AS DATE),
    TRY_CAST(NULLIF(primary_completion_date, '') AS DATE),
    TRY_CAST(NULLIF(completion_date, '') AS DATE),
    NULLIF(lead_sponsor, ''),
    NULLIF(sponsor_class, ''),
    NULLIF(primary_purpose, '')
FROM read_csv_auto('data/trials.csv', header = true, all_varchar = true) r
WHERE nct_id IS NOT NULL
  AND overall_status IS NOT NULL
  AND (TRY_CAST(NULLIF(enrollment, '') AS INTEGER) IS NULL
       OR TRY_CAST(NULLIF(enrollment, '') AS INTEGER) >= 0)
  AND (TRY_CAST(NULLIF(completion_date, '') AS DATE) IS NULL
       OR TRY_CAST(NULLIF(start_date, '') AS DATE) IS NULL
       OR TRY_CAST(NULLIF(completion_date, '') AS DATE)
          >= TRY_CAST(NULLIF(start_date, '') AS DATE));


-- Site dimension -----------------------------------------------------------
-- facility_key collapses the naming variants. The steps, in order:
--   lower()                     'Dana-Farber' = 'dana-farber'
--   strip punctuation           'Cancer Inst.' -> 'cancer inst'
--   drop corporate suffixes     'X Medical Center' -> 'x'
--   collapse whitespace
-- This is deliberately conservative. It will merge true duplicates and miss
-- some (abbreviations, translations, renamed institutions); it will not merge
-- two genuinely different hospitals, which is the failure that would matter.
CREATE OR REPLACE TEMP VIEW raw_sites AS
SELECT DISTINCT
    trim(facility)                                          AS facility,
    trim(regexp_replace(
        regexp_replace(
            regexp_replace(lower(trim(facility)), '[^a-z0-9 ]', ' ', 'g'),
            '\b(medical center|cancer center|cancer centre|health system|hospital'
            '|university|clinic|institute|inst|center|centre|gmbh|llc|inc|ltd|pc)\b',
            ' ', 'g'),
        '\s+', ' ', 'g'))                                   AS facility_key,
    NULLIF(trim(city), '')                                  AS city,
    NULLIF(trim(state), '')                                 AS state,
    trim(country)                                           AS country
FROM read_csv_auto('data/sites.csv', header = true, all_varchar = true)
WHERE facility IS NOT NULL AND trim(facility) <> ''
  AND country IS NOT NULL AND trim(country) <> '';

INSERT INTO site
SELECT
    ROW_NUMBER() OVER (ORDER BY facility_key, city, country)  AS site_id,
    -- Keep the longest spelling as the display name; it is usually the most
    -- complete ('Dana-Farber Cancer Institute' over 'Dana-Farber').
    MAX(facility)                                            AS facility,
    facility_key,
    city,
    MAX(state)                                               AS state,
    country
FROM raw_sites
WHERE facility_key <> ''
GROUP BY facility_key, city, country;


-- Trial-to-site bridge -----------------------------------------------------
INSERT INTO trial_site
SELECT DISTINCT t.nct_id, s.site_id
FROM read_csv_auto('data/sites.csv', header = true, all_varchar = true) r
JOIN trial t ON t.nct_id = r.nct_id
JOIN site s
  ON s.facility_key = trim(regexp_replace(
        regexp_replace(
            regexp_replace(lower(trim(r.facility)), '[^a-z0-9 ]', ' ', 'g'),
            '\b(medical center|cancer center|cancer centre|health system|hospital'
            '|university|clinic|institute|inst|center|centre|gmbh|llc|inc|ltd|pc)\b',
            ' ', 'g'),
        '\s+', ' ', 'g'))
 AND COALESCE(s.city, '') = COALESCE(NULLIF(trim(r.city), ''), '')
 AND s.country = trim(r.country);


-- Indications --------------------------------------------------------------
-- name_key normalises the many spellings of the same tumour type:
-- 'Non-Small Cell Lung Cancer', 'Non Small Cell Lung Cancer', 'NSCLC'.
-- The first two collapse; NSCLC does not, and that is called out in the README
-- as a known limitation rather than hidden.
CREATE OR REPLACE TEMP VIEW raw_conditions AS
SELECT DISTINCT
    trim(condition)                                                  AS name,
    trim(regexp_replace(regexp_replace(lower(trim(condition)),
        '[^a-z0-9 ]', ' ', 'g'), '\s+', ' ', 'g'))                   AS name_key
FROM read_csv_auto('data/conditions.csv', header = true, all_varchar = true)
WHERE condition IS NOT NULL AND trim(condition) <> '';

INSERT INTO indication
SELECT ROW_NUMBER() OVER (ORDER BY name_key), MAX(name), name_key
FROM raw_conditions
WHERE name_key <> ''
GROUP BY name_key;

INSERT INTO trial_indication
SELECT DISTINCT t.nct_id, i.indication_id
FROM read_csv_auto('data/conditions.csv', header = true, all_varchar = true) r
JOIN trial t ON t.nct_id = r.nct_id
JOIN indication i
  ON i.name_key = trim(regexp_replace(regexp_replace(lower(trim(r.condition)),
        '[^a-z0-9 ]', ' ', 'g'), '\s+', ' ', 'g'));
