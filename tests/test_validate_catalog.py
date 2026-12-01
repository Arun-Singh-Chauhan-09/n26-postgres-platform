import copy
import sys
from pathlib import Path

import pytest
import yaml

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from validate_catalog import validate  # noqa: E402

VALID = {
    "databases": [
        {
            "name": "payments-ledger",
            "owner_team": "payments",
            "tier": "critical",
            "size": "medium",
            "engine_version": "16",
            "data_classification": "confidential",
            "allowed_cidrs": ["10.20.0.0/16"],
        }
    ]
}


def with_change(**changes):
    catalog = copy.deepcopy(VALID)
    catalog["databases"][0].update(changes)
    return catalog


def test_valid_catalog_passes():
    assert validate(VALID) == []


def test_repo_catalog_passes():
    repo_catalog = Path(__file__).resolve().parents[1] / "catalog" / "databases.yaml"
    assert validate(yaml.safe_load(repo_catalog.read_text())) == []


@pytest.mark.parametrize(
    "changes, expected",
    [
        ({"allowed_cidrs": ["0.0.0.0/0"]}, "not a private network"),
        ({"allowed_cidrs": ["10.0.0.0/8"]}, "wider than /16"),
        ({"allowed_cidrs": ["10.20.0.1/16"]}, "not a valid CIDR"),
        ({"allowed_cidrs": []}, "non-empty list"),
        ({"tier": "standard"}, "confidential data must use tier 'critical'"),
        ({"tier": "gold"}, "tier must be one of"),
        ({"size": "xxl"}, "size must be one of"),
        ({"engine_version": "12"}, "engine_version must be one of"),
        ({"name": "Payments_DB"}, "name must be"),
    ],
)
def test_policy_violations(changes, expected):
    errors = validate(with_change(**changes))
    assert any(expected in e for e in errors), errors


def test_engine_version_as_number_is_accepted():
    assert validate(with_change(engine_version=16)) == []


def test_missing_fields_reported():
    catalog = copy.deepcopy(VALID)
    del catalog["databases"][0]["owner_team"]
    assert validate(catalog) == ["payments-ledger: missing fields: owner_team"]


def test_duplicate_names_rejected():
    catalog = copy.deepcopy(VALID)
    catalog["databases"].append(copy.deepcopy(catalog["databases"][0]))
    assert "payments-ledger: duplicate name" in validate(catalog)


def test_empty_catalog_rejected():
    assert validate({"databases": []}) == ["catalog must contain a non-empty 'databases' list"]
