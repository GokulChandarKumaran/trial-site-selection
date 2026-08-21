"""
Extract oncology trials + their investigator sites from the ClinicalTrials.gov v2 API.

Site selection needs institution-level granularity, so LocationFacility is the
field that matters most here — city alone cannot distinguish Dana-Farber from
the community hospital down the road.

    python src/fetch.py --max-studies 40000

Writes to data/: trials.csv, sites.csv, conditions.csv
"""

from __future__ import annotations

import argparse
import csv
import json
import time
import urllib.parse
import urllib.request
from pathlib import Path

BASE = "https://clinicaltrials.gov/api/v2/studies"
PAGE_SIZE = 1000
FIELDS = [
    "NCTId", "BriefTitle", "OverallStatus", "Phase", "StudyType",
    "EnrollmentCount", "EnrollmentType",
    "StartDate", "PrimaryCompletionDate", "CompletionDate",
    "LeadSponsorName", "LeadSponsorClass",
    "Condition",
    "LocationFacility", "LocationCity", "LocationState", "LocationCountry",
    "DesignPrimaryPurpose",
]


def dig(d, *path, default=None):
    cur = d
    for key in path:
        if not isinstance(cur, dict) or key not in cur:
            return default
        cur = cur[key]
    return cur


def fetch(condition: str, max_studies: int):
    token, seen = None, 0
    while seen < max_studies:
        params = {
            "query.cond": condition,
            "pageSize": str(min(PAGE_SIZE, max_studies - seen)),
            "fields": ",".join(FIELDS),
        }
        if token:
            params["pageToken"] = token

        with urllib.request.urlopen(
            f"{BASE}?{urllib.parse.urlencode(params)}", timeout=120
        ) as resp:
            payload = json.load(resp)

        studies = payload.get("studies", [])
        if not studies:
            break
        yield from studies

        seen += len(studies)
        if seen % 5000 == 0 or seen >= max_studies:
            print(f"  {seen:,}")

        token = payload.get("nextPageToken")
        if not token:
            break
        time.sleep(0.25)


def highest_phase(phases: list[str]) -> str:
    for candidate in ("PHASE4", "PHASE3", "PHASE2", "PHASE1", "EARLY_PHASE1"):
        if candidate in phases:
            return candidate
    return ""


def normalise_date(raw: str) -> str:
    """'2019-04' -> '2019-04-01'. Day precision is noise over multi-year trials."""
    if not raw:
        return ""
    return raw + "-01" if len(raw) == 7 else raw


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--condition", default="cancer")
    ap.add_argument("--max-studies", type=int, default=40_000)
    ap.add_argument("--out", type=Path, default=Path("data"))
    args = ap.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)

    trials, sites, conditions = [], [], []

    print(f"Fetching up to {args.max_studies:,} '{args.condition}' trials...")
    for study in fetch(args.condition, args.max_studies):
        proto = study.get("protocolSection", {})
        nct = dig(proto, "identificationModule", "nctId")
        if not nct:
            continue

        trials.append({
            "nct_id": nct,
            "brief_title": (dig(proto, "identificationModule", "briefTitle", default="") or "")[:400],
            "overall_status": dig(proto, "statusModule", "overallStatus", default=""),
            "study_type": dig(proto, "designModule", "studyType", default=""),
            "phase": highest_phase(dig(proto, "designModule", "phases", default=[]) or []),
            "enrollment": dig(proto, "designModule", "enrollmentInfo", "count", default=""),
            "enrollment_type": dig(proto, "designModule", "enrollmentInfo", "type", default=""),
            "start_date": normalise_date(dig(proto, "statusModule", "startDateStruct", "date", default="")),
            "primary_completion_date": normalise_date(dig(proto, "statusModule", "primaryCompletionDateStruct", "date", default="")),
            "completion_date": normalise_date(dig(proto, "statusModule", "completionDateStruct", "date", default="")),
            "lead_sponsor": dig(proto, "sponsorCollaboratorsModule", "leadSponsor", "name", default=""),
            "sponsor_class": dig(proto, "sponsorCollaboratorsModule", "leadSponsor", "class", default=""),
            "primary_purpose": dig(proto, "designModule", "designInfo", "primaryPurpose", default=""),
        })

        for cond in (dig(proto, "conditionsModule", "conditions", default=[]) or []):
            conditions.append({"nct_id": nct, "condition": cond.strip()[:200]})

        for loc in (dig(proto, "contactsLocationsModule", "locations", default=[]) or []):
            facility = (loc.get("facility") or "").strip()
            if not facility:
                continue        # a site we cannot name is a site we cannot rank
            sites.append({
                "nct_id": nct,
                "facility": facility[:300],
                "city": (loc.get("city") or "").strip()[:120],
                "state": (loc.get("state") or "").strip()[:120],
                "country": (loc.get("country") or "").strip()[:120],
            })

    print("\nWriting:")
    for name, rows in (("trials", trials), ("sites", sites), ("conditions", conditions)):
        path = args.out / f"{name}.csv"
        with path.open("w", encoding="utf-8", newline="") as f:
            w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
            w.writeheader()
            w.writerows(rows)
        print(f"  {path.name:<18} {len(rows):>9,}")


if __name__ == "__main__":
    main()
