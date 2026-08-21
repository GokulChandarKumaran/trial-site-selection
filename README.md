# Clinical Trial Site Selection — a competition-aware feasibility model

Picking the wrong investigator sites is the most common reason clinical trials
miss enrollment, and missing enrollment is what delays a drug. Roughly a third of
sites in large trials enroll one patient or none.

Feasibility assessments evaluate each site in isolation: how many trials has it
run, how fast did it recruit. Almost none quantify the thing that determines
whether a site can actually take your patients — **how many other trials are
already competing for them.**

This project builds that measure from the public trial registry, tests whether it
predicts failure, and turns the result into a ranked site recommendation.

**Stack:** SQL (recursive-free but window-heavy: interval self-joins, stratified
hypothesis testing, min-max scoring) · DuckDB · Python for extraction

---

## Findings

### 1. Accrual is the single biggest killer of oncology trials

Of 14,593 terminated, withdrawn or suspended oncology trials:

| Stated reason | Trials | Share |
|---|---|---|
| **Failure to accrue patients** | **4,906** | **33.6%** |
| Other / unclassified | 4,207 | 28.8% |
| Funding or business decision | 1,951 | 13.4% |
| Not stated | 1,615 | 11.1% |
| Safety or toxicity | 796 | 5.5% |
| Administrative | 549 | 3.8% |
| Futility or lack of efficacy | 453 | 3.1% |
| COVID-19 | 116 | 0.8% |

Recruitment failure ends more trials than **funding, safety and futility
combined.** It is a site-selection problem, not a science problem.

### 2. Competition raises accrual failure — but only where there is no redundancy

Competing trials were computed with a temporal interval self-join: two trials
compete if they share a site, share an indication, and their recruitment windows
overlap. Trials were then stratified by site count, because size and competition
are confounded (see below), and split at each stratum's own median competition.

| Stratum | Low competition | High competition | Difference | z | Verdict |
|---|---|---|---|---|---|
| **1 site** | 7.93% | **10.41%** | **+2.47pp** | **4.49** | **p < 0.05** |
| 2–5 sites | 8.79% | 8.27% | −0.52pp | −0.55 | not significant |
| 6–20 sites | 7.59% | 6.16% | −1.43pp | −1.46 | not significant |
| 21+ sites | 4.11% | 4.21% | +0.10pp | 0.11 | not significant |

**A single-site trial at a crowded site is 31% more likely to be abandoned for
failure to recruit.** Add a second site and the effect disappears.

The mechanism is straightforward: one site means one patient pool. If three other
trials in the same indication are open at that hospital, there is nowhere else to
go. A twenty-site trial absorbs local competition elsewhere.

**This only became visible after fixing the outcome variable.** Tested against
*all-cause* termination, competition showed nothing in any stratum — because
all-cause termination is dominated by funding cuts, interim futility and safety
signals, none of which competition should affect. The hypothesis only ever
predicted one failure mode, so that is the one that had to be measured.

### 3. The most experienced centres are the least available

Top sites for a US breast-cancer trial, scored on recruitment rate, indication
experience, and current crowding:

| Site | Trials | Patients/month | Trials competing now | Score |
|---|---|---|---|---|
| Middlesex Hospital Cancer Center, CT | 7 | **23.75** | 0 | **70.8** |
| William Beaumont Hospital, MI | 3 | 18.18 | 1 | 57.6 |
| Siteman Cancer Center, MO | 7 | 14.36 | 3 | 49.2 |
| **Memorial Sloan Kettering, NY** | **134** | 1.02 | **14** | 40.1 |
| **Dana-Farber, MA** | **150** | 1.16 | **32** | 32.4 |

Sloan Kettering and Dana-Farber have run 20–50× more trials in this indication
than anyone else — and have 14 and 32 competing trials open right now. For a
single-site trial, finding 2 in this repository says that is exactly the wrong
choice, however good the institution.

### 4. 15.5% of registry "sites" are not sites

| Filter stage | Trial-site pairs |
|---|---|
| All pairs extracted | 385,155 |
| After removing placeholders | 325,607 (**−59,548**) |
| Completed, with enrollment and dates, ≤3 sites | 12,238 |
| Passing plausibility ceiling | 11,781 |
| Distinct sites with any evidence | 5,646 |
| Sites with enough evidence to rank | **526** |

Sponsors routinely register a location as `Novartis Investigative Site` or
`Research Site` rather than naming the hospital. Left in, these dominate any
leaderboard, because one placeholder absorbs dozens of trials. Filtering them
removes **59,548 rows — 15.5% of the dataset.**

---

## The central data problem, and how it is handled

**ClinicalTrials.gov publishes enrollment per trial. It does not publish
enrollment per site.**

The usual workaround — `total_enrollment / site_count` — assumes recruitment is
spread evenly. It is not: it is heavily skewed, which is exactly why a third of
sites in large trials enroll nothing. Applying that formula would make every
site in a 200-site trial look identically productive.

Instead, productivity is derived **only where attribution error is bounded**:

| Sites in trial | Attribution | Weight |
|---|---|---|
| 1 | Exact — trial enrollment *is* site enrollment | 1.00 |
| 2 | Error at most 2× | 0.60 |
| 3 | Error at most 3× | 0.40 |
| 4+ | **Excluded from productivity entirely** | — |

Large trials still contribute to experience and crowding, where site count does
not distort the measure. This costs a great deal of sample size — 526 rankable
sites out of 115,077 — and buys a number that means what it says.

A plausibility ceiling of 30 patients/month/site is also applied. Before it, the
leaderboard was topped by a site apparently recruiting **1,725 patients per
month**: a multi-site trial that registered only one location.

---

## Honest limitations

Stated because they bound what the findings support.

**Rates for large centres are underestimated.** A site's productivity comes only
from its ≤3-site trials, which for Sloan Kettering means small early-phase
studies. Their 1.02 patients/month reflects that subset, not their capability on
a large trial. The ranking is therefore most trustworthy for *single-site*
feasibility — which happens to be the case where finding 2 says competition
matters, but it is a real constraint.

**Indication matching is string-based.** `Non-Small Cell Lung Cancer` and
`Non Small Cell Lung Cancer` collapse; `NSCLC` does not. Proper work needs an
ontology (MeSH, OncoTree). 18,761 distinct indication strings is far more than
there are distinct cancers.

**Facility deduplication merged only 2.5%** of name variants. Conservative on
purpose — merging two genuinely different hospitals is the worse error — but it
leaves real duplicates. The source even contains `Dana=Farber Cancer Institute`
with an equals sign, which no rule of mine catches.

**Registry dates are planned, not actual**, and are often not updated. Overlap
windows are therefore approximate.

**Four strata were tested.** The 1-site result clears the threshold by a wide
margin (z = 4.49, p < 0.00001), so multiple comparisons do not explain it — but
the three nulls should not be read as evidence of no effect either.

**The scoring weights are a judgement, not a fitted model.** There is no labelled
"good site" outcome to train against, so they are exposed as constants at the top
of `06_recommend_sites.sql` to be argued with rather than buried.

---

## The SQL

| File | What it does | Techniques |
|---|---|---|
| [`01_schema.sql`](sql/01_schema.sql) | Physical schema | 3NF, PK/FK, `CHECK` constraints, purpose-chosen indexes |
| [`02_load.sql`](sql/02_load.sql) | Load and conform | Facility/indication key normalisation, constraint-safe filtering |
| [`03_site_productivity.sql`](sql/03_site_productivity.sql) | Recruitment rate | Weighted aggregation, placeholder exclusion, exclusion-funnel diagnostics |
| [`04_competitive_density.sql`](sql/04_competitive_density.sql) | Who competes with whom | **Temporal interval self-join**, stratified comparison, confound discussion |
| [`05_accrual_failure.sql`](sql/05_accrual_failure.sql) | Does it predict failure? | Free-text classification, **two-proportion z-test in SQL** |
| [`06_recommend_sites.sql`](sql/06_recommend_sites.sql) | Ranked recommendation | Min-max normalisation, weighted scoring, parameterised views |

Standard SQL throughout. Only `read_csv_auto()` in `02_load.sql` is
DuckDB-specific; point it at real tables and this runs on Postgres.

## Running it

```bash
pip install duckdb pandas

python src/fetch.py --max-studies 40000     # public API, no key needed
python src/fetch_why_stopped.py             # termination reasons
python src/build.py --explain               # schema + load, with query plan
```

Then execute any file in `sql/` against `data/trials.duckdb`.

## Schema

```
trial (40,000)                  nct_id PK, status, phase, enrollment, dates, sponsor
  |-- trial_site (385,155)      nct_id FK, site_id FK          -> site (115,077)
  |-- trial_indication (89,038) nct_id FK, indication_id FK    -> indication (18,761)
```

## Data

[ClinicalTrials.gov API v2](https://clinicaltrials.gov/data-api/api) — public, no
authentication. Not redistributed; the fetch scripts reproduce it.

## License

MIT — see [LICENSE](LICENSE).
