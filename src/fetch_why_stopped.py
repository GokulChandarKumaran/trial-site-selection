"""
Fetch the stated reason trials stopped, for the terminated/withdrawn/suspended set.

Why this is a separate extract: the competition hypothesis predicts that a
crowded site leads to slow accrual, which leads to termination FOR THAT REASON.
All-cause termination is the wrong outcome variable — it is dominated by
funding cuts, futility at interim analysis, safety signals and sponsor strategy,
none of which competition should affect.

WhyStopped is free text, so it is classified by keyword in SQL rather than
trusted as a category.

    python src/fetch_why_stopped.py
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
STATUSES = ["TERMINATED", "WITHDRAWN", "SUSPENDED"]


def fetch(condition: str, status: str, max_studies: int):
    token, seen = None, 0
    while seen < max_studies:
        params = {
            "query.cond": condition,
            "filter.overallStatus": status,
            "pageSize": "1000",
            "fields": "NCTId,WhyStopped,OverallStatus",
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

        token = payload.get("nextPageToken")
        if not token:
            break
        time.sleep(0.25)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--condition", default="cancer")
    ap.add_argument("--max-per-status", type=int, default=10_000)
    ap.add_argument("--out", type=Path, default=Path("data/why_stopped.csv"))
    args = ap.parse_args()

    rows = []
    for status in STATUSES:
        n = 0
        for study in fetch(args.condition, status, args.max_per_status):
            proto = study.get("protocolSection", {})
            nct = proto.get("identificationModule", {}).get("nctId")
            why = proto.get("statusModule", {}).get("whyStopped", "")
            if not nct:
                continue
            rows.append({
                "nct_id": nct,
                "overall_status": status,
                "why_stopped": (why or "").replace("\n", " ").strip()[:500],
            })
            n += 1
        print(f"  {status:<12} {n:>6,}")

    args.out.parent.mkdir(parents=True, exist_ok=True)
    with args.out.open("w", encoding="utf-8", newline="") as f:
        w = csv.DictWriter(f, fieldnames=["nct_id", "overall_status", "why_stopped"])
        w.writeheader()
        w.writerows(rows)

    stated = sum(1 for r in rows if r["why_stopped"])
    print(f"\n{args.out}: {len(rows):,} rows, {stated:,} with a stated reason "
          f"({100 * stated / max(len(rows), 1):.1f}%)")


if __name__ == "__main__":
    main()
