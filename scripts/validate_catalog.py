#!/usr/bin/env python3
"""Check the self-service database catalog against platform policy.

Runs in CI on every pull request that touches catalog/databases.yaml, so a
bad request is rejected with a clear message before Terraform ever plans it.

Usage: python scripts/validate_catalog.py [catalog/databases.yaml]
"""
from __future__ import annotations

import ipaddress
import re
import sys
from pathlib import Path

import yaml

TIERS = {"critical", "standard"}
SIZES = {"small", "medium", "large"}
ENGINE_VERSIONS = {"15", "16"}
CLASSIFICATIONS = {"public", "internal", "confidential"}
NAME_RE = re.compile(r"^[a-z][a-z0-9-]{2,30}[a-z0-9]$")
REQUIRED = (
    "name",
    "owner_team",
    "tier",
    "size",
    "engine_version",
    "data_classification",
    "allowed_cidrs",
)
# Anything wider than a /16 is almost always a mistake for database access.
MIN_PREFIX = 16


def _check_cidrs(name: str, cidrs: object) -> list[str]:
    if not isinstance(cidrs, list) or not cidrs:
        return [f"{name}: allowed_cidrs must be a non-empty list"]
    errors = []
    for cidr in cidrs:
        try:
            net = ipaddress.ip_network(str(cidr), strict=True)
        except ValueError:
            errors.append(f"{name}: '{cidr}' is not a valid CIDR")
            continue
        if not net.is_private:
            errors.append(
                f"{name}: {cidr} is not a private network; databases are never reachable from the internet"
            )
        elif net.prefixlen < MIN_PREFIX:
            errors.append(f"{name}: {cidr} is wider than /{MIN_PREFIX}; ask for the narrowest range you need")
    return errors


def validate(catalog: object) -> list[str]:
    """Return a list of policy violations. An empty list means the catalog is valid."""
    dbs = catalog.get("databases") if isinstance(catalog, dict) else None
    if not isinstance(dbs, list) or not dbs:
        return ["catalog must contain a non-empty 'databases' list"]

    errors: list[str] = []
    seen: set[str] = set()
    for index, db in enumerate(dbs, start=1):
        if not isinstance(db, dict):
            errors.append(f"entry #{index}: must be a mapping")
            continue
        name = str(db.get("name", f"entry #{index}"))
        missing = [field for field in REQUIRED if field not in db]
        if missing:
            errors.append(f"{name}: missing fields: {', '.join(missing)}")
            continue

        if not NAME_RE.match(name):
            errors.append(f"{name}: name must be 4-32 chars of lowercase letters, digits and hyphens")
        if name in seen:
            errors.append(f"{name}: duplicate name")
        seen.add(name)

        if db["tier"] not in TIERS:
            errors.append(f"{name}: tier must be one of {sorted(TIERS)}")
        if db["size"] not in SIZES:
            errors.append(f"{name}: size must be one of {sorted(SIZES)}")
        if str(db["engine_version"]) not in ENGINE_VERSIONS:
            errors.append(f"{name}: engine_version must be one of {sorted(ENGINE_VERSIONS)}")
        if db["data_classification"] not in CLASSIFICATIONS:
            errors.append(f"{name}: data_classification must be one of {sorted(CLASSIFICATIONS)}")
        elif db["data_classification"] == "confidential" and db["tier"] != "critical":
            errors.append(
                f"{name}: confidential data must use tier 'critical' (Multi-AZ, 14-day backups, deletion protection)"
            )

        errors.extend(_check_cidrs(name, db["allowed_cidrs"]))
    return errors


def main(argv: list[str]) -> int:
    path = Path(argv[1] if len(argv) > 1 else "catalog/databases.yaml")
    try:
        catalog = yaml.safe_load(path.read_text())
    except (OSError, yaml.YAMLError) as exc:
        print(f"ERROR: cannot read {path}: {exc}")
        return 1

    errors = validate(catalog)
    if errors:
        print(f"Catalog policy check FAILED ({len(errors)} problem(s)):")
        for err in errors:
            print(f"  - {err}")
        return 1
    print(f"Catalog policy check passed: {len(catalog['databases'])} database(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
