#!/usr/bin/env python3
"""Write probe: measures what an application sees during a database incident.

Every --interval seconds it inserts one row through the read-write service
and remembers the id of every write the database acknowledged. At the end it:
  1. reports write availability and the longest outage, and
  2. checks that every acknowledged write still exists (no data loss).

Exit code 1 if any acknowledged write was lost.
Needs DATABASE_URL (CloudNativePG's <cluster>-app secret, key "uri").
"""
from __future__ import annotations

import argparse
import os
import sys
import time
from datetime import datetime, timezone

import psycopg

CREATE = (
    "CREATE TABLE IF NOT EXISTS write_probe ("
    " id bigserial PRIMARY KEY,"
    " written_at timestamptz NOT NULL DEFAULT now())"
)


def log(msg: str) -> None:
    print(f"{datetime.now(timezone.utc):%H:%M:%S.%f}"[:-3] + f"  {msg}", flush=True)


def connect(dsn: str) -> psycopg.Connection:
    return psycopg.connect(dsn, connect_timeout=2, autocommit=True)


def count_surviving(dsn: str, acked: list[int], attempts: int = 10) -> int | None:
    """How many acknowledged ids are still present. Retries while the cluster settles."""
    for _ in range(attempts):
        try:
            with connect(dsn) as conn:
                row = conn.execute(
                    "SELECT count(*) FROM write_probe WHERE id = ANY(%s)", (acked,)
                ).fetchone()
                return int(row[0])
        except psycopg.Error as exc:
            log(f"verify failed, retrying: {exc.__class__.__name__}")
            time.sleep(3)
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--duration", type=float, default=120, help="seconds to run")
    parser.add_argument("--interval", type=float, default=0.2, help="seconds between writes")
    args = parser.parse_args()
    dsn = os.environ["DATABASE_URL"]

    with connect(dsn) as conn:
        conn.execute(CREATE)

    acked: list[int] = []
    attempts = failures = outages = 0
    longest = 0.0
    outage_started: float | None = None
    conn: psycopg.Connection | None = None
    deadline = time.monotonic() + args.duration
    log(f"probe started: one write every {args.interval}s for {args.duration:.0f}s")

    while time.monotonic() < deadline:
        attempts += 1
        try:
            if conn is None or conn.closed:
                conn = connect(dsn)
            row = conn.execute("INSERT INTO write_probe DEFAULT VALUES RETURNING id").fetchone()
            acked.append(int(row[0]))
            if outage_started is not None:
                outage = time.monotonic() - outage_started
                longest = max(longest, outage)
                log(f"writes RECOVERED after {outage:.1f}s")
                outage_started = None
        except psycopg.Error as exc:
            failures += 1
            if conn is not None:
                try:
                    conn.close()
                except psycopg.Error:
                    pass
                conn = None
            if outage_started is None:
                outage_started = time.monotonic()
                outages += 1
                log(f"write FAILED: {exc.__class__.__name__}: {str(exc).strip()[:120]}")
        time.sleep(args.interval)

    if outage_started is not None:
        longest = max(longest, time.monotonic() - outage_started)
    if conn is not None:
        conn.close()

    surviving = count_surviving(dsn, acked)
    availability = 100.0 * (attempts - failures) / attempts if attempts else 0.0

    print("\n=== write probe summary ===")
    print(f"write attempts        : {attempts}")
    print(f"failed attempts       : {failures}")
    print(f"write availability    : {availability:.2f}%")
    print(f"outages               : {outages}")
    print(f"longest outage        : {longest:.1f}s")
    print(f"acknowledged writes   : {len(acked)}")
    if surviving is None:
        print("acknowledged & present: UNKNOWN (could not verify)")
        return 2
    lost = len(acked) - surviving
    print(f"acknowledged & present: {surviving}")
    print(f"LOST acknowledged     : {lost}")
    return 1 if lost else 0


if __name__ == "__main__":
    sys.exit(main())
