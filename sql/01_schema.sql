-- ============================================================================
-- 01 — Physical schema
-- ============================================================================
-- Normalised to third normal form with a deduplicated site dimension. The raw
-- extract repeats a facility name once per trial it ran; ranking sites requires
-- one row per site, so the dimension has to be built rather than assumed.
--
-- Constraints are declared, not documented. A CHECK that completion cannot
-- precede start means a bad record fails at load rather than quietly skewing a
-- duration average three queries downstream.
--
-- Written for DuckDB; the DDL is standard and runs on Postgres unchanged.
-- ============================================================================

DROP TABLE IF EXISTS trial_indication;
DROP TABLE IF EXISTS trial_site;
DROP TABLE IF EXISTS indication;
DROP TABLE IF EXISTS site;
DROP TABLE IF EXISTS trial;


CREATE TABLE trial (
    nct_id                   VARCHAR(11)  PRIMARY KEY,
    brief_title              VARCHAR(400) NOT NULL,
    overall_status           VARCHAR(40)  NOT NULL,
    study_type               VARCHAR(20),
    phase                    VARCHAR(15),
    enrollment               INTEGER,
    enrollment_type          VARCHAR(12),
    start_date               DATE,
    primary_completion_date  DATE,
    completion_date          DATE,
    lead_sponsor             VARCHAR(300),
    sponsor_class            VARCHAR(20),
    primary_purpose          VARCHAR(30),

    -- Registry data contains occasional impossible values. Reject them here.
    CHECK (enrollment IS NULL OR enrollment >= 0),
    CHECK (completion_date IS NULL OR start_date IS NULL
           OR completion_date >= start_date),
    CHECK (phase IS NULL OR phase IN
           ('EARLY_PHASE1','PHASE1','PHASE2','PHASE3','PHASE4',''))
);


-- The site dimension. facility_key exists because the registry has no site
-- identifier: the same hospital appears as 'Dana-Farber Cancer Institute',
-- 'Dana Farber Cancer Institute' and 'Dana-Farber Cancer Inst.'. Without
-- normalisation each variant looks like a different, less experienced site.
CREATE TABLE site (
    site_id       INTEGER      PRIMARY KEY,
    facility      VARCHAR(300) NOT NULL,
    facility_key  VARCHAR(300) NOT NULL,
    city          VARCHAR(120),
    state         VARCHAR(120),
    country       VARCHAR(120) NOT NULL,
    UNIQUE (facility_key, city, country)
);


CREATE TABLE trial_site (
    nct_id   VARCHAR(11) NOT NULL REFERENCES trial(nct_id),
    site_id  INTEGER     NOT NULL REFERENCES site(site_id),
    PRIMARY KEY (nct_id, site_id)
);


CREATE TABLE indication (
    indication_id  INTEGER      PRIMARY KEY,
    name           VARCHAR(200) NOT NULL,
    name_key       VARCHAR(200) NOT NULL UNIQUE
);


CREATE TABLE trial_indication (
    nct_id         VARCHAR(11) NOT NULL REFERENCES trial(nct_id),
    indication_id  INTEGER     NOT NULL REFERENCES indication(indication_id),
    PRIMARY KEY (nct_id, indication_id)
);


-- Indexes chosen from the access patterns in 03-06, not speculatively.
-- The competitive-density query is the expensive one: it self-joins trial_site
-- against itself through trial_indication and filters on overlapping date
-- ranges, so site_id and the date columns are what need covering.
CREATE INDEX idx_trial_site_site      ON trial_site(site_id);
CREATE INDEX idx_trial_site_nct       ON trial_site(nct_id);
CREATE INDEX idx_trial_dates          ON trial(start_date, completion_date);
CREATE INDEX idx_trial_status         ON trial(overall_status);
CREATE INDEX idx_trial_indication_ind ON trial_indication(indication_id);
CREATE INDEX idx_site_country         ON site(country);
