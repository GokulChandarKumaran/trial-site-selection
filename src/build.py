"""
Build the database: create schema, load extracts, report what landed.

    python src/build.py                    # build data/trials.duckdb
    python src/build.py --explain          # also print EXPLAIN for the hot query
"""

from __future__ import annotations

import argparse
import re
import time
from pathlib import Path

import duckdb

SQL_DIR = Path("sql")
DB_PATH = Path("data/trials.duckdb")


def statements(path: Path) -> list[str]:
    text = re.sub(r"--[^\n]*", "", path.read_text(encoding="utf-8"))
    return [s.strip() for s in text.split(";") if s.strip()]


def run_file(con, path: Path) -> float:
    start = time.perf_counter()
    for stmt in statements(path):
        con.execute(stmt)
    elapsed = time.perf_counter() - start
    print(f"  {path.name:<20} {elapsed:6.2f}s")
    return elapsed


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--db", type=Path, default=DB_PATH)
    ap.add_argument("--explain", action="store_true")
    args = ap.parse_args()

    args.db.parent.mkdir(parents=True, exist_ok=True)
    if args.db.exists():
        args.db.unlink()

    con = duckdb.connect(str(args.db))

    print("Building schema and loading data:")
    run_file(con, SQL_DIR / "01_schema.sql")
    run_file(con, SQL_DIR / "02_load.sql")

    print("\nRow counts:")
    for table in ("trial", "site", "trial_site", "indication", "trial_indication"):
        n = con.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]
        print(f"  {table:<18} {n:>9,}")

    # How much did facility-name normalisation actually merge?
    raw, merged = con.execute("""
        SELECT COUNT(DISTINCT facility), COUNT(DISTINCT facility_key) FROM site
    """).fetchone()
    print(f"\nFacility normalisation: {raw:,} distinct spellings "
          f"-> {merged:,} keys ({100 * (1 - merged / raw):.1f}% merged)")

    if args.explain:
        print("\nEXPLAIN — competitive density join:")
        plan = con.execute("""
            EXPLAIN
            SELECT ts.site_id, COUNT(DISTINCT other.nct_id)
            FROM trial_site ts
            JOIN trial t          ON t.nct_id = ts.nct_id
            JOIN trial_indication ti ON ti.nct_id = ts.nct_id
            JOIN trial_indication oti ON oti.indication_id = ti.indication_id
            JOIN trial_site other ON other.nct_id = oti.nct_id
                                 AND other.site_id = ts.site_id
            JOIN trial ot         ON ot.nct_id = other.nct_id
            WHERE other.nct_id <> ts.nct_id
              AND ot.start_date <= t.completion_date
              AND ot.completion_date >= t.start_date
            GROUP BY ts.site_id
        """).fetchall()
        for row in plan:
            print("   ", row[-1][:160])

    con.close()
    print(f"\nDatabase written to {args.db}")


if __name__ == "__main__":
    main()
