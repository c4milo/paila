"""Reads paila's JSON as colibri's bench/report_latency.py reads oha's (docs/design.md §11.1).

It takes the fixed result of src/report/report_test.zig, which `zig build test-report` holds to
the same bytes, and applies the names and the arithmetic of `read_runs` and `refusals` of
bench/report_latency.py. A member that the report could not read, or a value it would read
another way, fails the check.

    python3 tools/report_json_check.py src/report/testdata/result.json
"""

import json
import pathlib
import sys

# Milliseconds in a second: the report multiplies each of oha's times by it.
MS = 1000.0
PERCENTILES = ("p50", "p99", "p99.9")


def read(path):
    """The measurement that `read_runs` makes of one JSON file."""
    data = json.loads(pathlib.Path(path).read_text())
    codes = data.get("statusCodeDistribution") or {}
    answered = sum(codes.values())
    measurement = {
        "rps": data["summary"]["requestsPerSec"],
        "ok": answered > 0 and codes.get("200", 0) == answered and data["summary"]["successRate"] == 1.0,
        "success rate": data["summary"]["successRate"],
        "answered": answered,
    }
    for name in PERCENTILES:
        measurement[name] = data["latencyPercentiles"][name] * MS
    errors = data.get("errorDistribution") or {}
    named = [(f"status {code}", count) for code, count in sorted(codes.items()) if code != "200"]
    measurement["refusals"] = named + sorted(errors.items())
    return measurement


def main():
    got = read(sys.argv[1])
    expected = {
        "rps": 191.923,
        "ok": False,
        "success rate": 0.997,
        "answered": 997,
        "p50": 0.101999,
        "p99": 2.105999,
        "p99.9": 50.0,
        "refusals": [("status 503", 1), ("closed", 1), ("no response", 1), ("queue full", 1)],
    }
    failed = False
    for name, value in expected.items():
        same = abs(got[name] - value) < 1e-9 if isinstance(value, float) else got[name] == value
        if not same:
            print(f"report_json_check: {name} is {got[name]!r}, and the report expects {value!r}")
            failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
