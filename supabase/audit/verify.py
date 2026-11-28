#!/usr/bin/env python3
"""Verify migration SHA-256 and compare a read-only application catalog."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
SUPABASE = ROOT / "supabase"
ARCHIVES = {"backup_v13_9_0_20261117", "backup_v13_10_0_20261119"}
OBJECT_KEYS = {
    "func": ("schema", "name", "args"),
    "tables": ("name",),
    "constraints": ("relation", "name"),
    "indexes": ("relation", "name"),
    "triggers": ("relation", "name"),
    "policies": ("tablename", "policyname"),
}


def verify_checksums():
    paths = {p.relative_to(ROOT).as_posix()
             for folder in ("migrations", "history/001-025", "bootstrap")
             for p in (SUPABASE / folder).glob("*.sql")}
    approved = {}
    for line in (SUPABASE / "SHA256SUMS").read_text().splitlines():
        sha256, name = line.split("  ", 1)
        if name in approved:
            raise SystemExit(f"Duplicate checksum entry: {name}")
        approved[name] = sha256
    if paths != approved.keys():
        raise SystemExit(f"Unregistered or missing SQL: {sorted(paths ^ approved.keys())}")
    for name, expected in approved.items():
        if hashlib.sha256((ROOT / name).read_bytes()).hexdigest() != expected:
            raise SystemExit(f"SHA-256 mismatch: {name}")
    print(f"SHA-256 verified for {len(approved)} SQL files")


def index_snapshot(snapshot):
    result = {}
    for kind, keys in OBJECT_KEYS.items():
        items = result[kind] = {}
        for item in snapshot[kind]:
            relation = item.get("relation", item.get("tablename", item.get("name", "")))
            if kind != "func" and relation.removeprefix("g19_private.") in ARCHIVES:
                continue
            items[tuple(item[key] for key in keys)] = item
    return result


def compare(expected, actual):
    left, right = map(index_snapshot, (expected, actual))
    changes = []
    for kind in OBJECT_KEYS:
        for key in sorted(left[kind].keys() | right[kind].keys()):
            if left[kind].get(key) != right[kind].get(key):
                changes.append(f"{kind}: {'.'.join(key)}")
    if changes:
        raise SystemExit("Application catalog drift:\n" + "\n".join(changes))
    print("Application catalog matches: " + ", ".join(f"{k}={len(v)}" for k,v in left.items()))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--catalog", action="store_true",
                        help="Compare using psql connection environment (PGHOST, PGDATABASE, etc.)")
    parser.add_argument("--psql", default="psql")
    args = parser.parse_args()
    verify_checksums()
    if args.catalog:
        actual = json.loads(subprocess.check_output(
            [args.psql, "-XqAt", "-v", "ON_ERROR_STOP=1", "-f", str(SUPABASE / "audit/catalog.sql")],
            text=True))
        expected = json.loads((SUPABASE / "audit/baseline-catalog.json").read_text())
        compare(expected, actual)


if __name__ == "__main__":
    main()
