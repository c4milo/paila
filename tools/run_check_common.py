"""The helpers that each check of tools/run_check.py and tools/run_check_ends.py reads: a failure,
INV-1, and a run whose requests were each answered with one status."""

import sys

# The causes a request may end for with no response (docs/design.md §11.1).
CAUSES = {"refused", "reset", "closed", "malformed", "invalid", "too_large", "queue full", "no response"}


def fail(message):
    print(f"run_check.py: {message}")
    sys.exit(1)


def invariant(own):
    """INV-1 of docs/design.md §2: each planned request ended in exactly one way."""
    requests = own["requests"]
    ended = requests["answered"] + requests["failed"] + requests["refused"] + requests["unanswered"]
    if requests["planned"] != ended:
        fail(f"INV-1 does not hold: {requests}")
    if requests["sent"] < requests["answered"]:
        fail(f"more requests answered than sent: {requests}")


def all_answered(data, count, status):
    """Each of `count` requests was sent and answered with `status`, and none ended another way."""
    own = data["paila"]
    invariant(own)
    requests = own["requests"]
    expected = {"planned": count, "sent": count, "answered": count, "failed": 0, "refused": 0, "unanswered": 0}
    for name, value in expected.items():
        if requests[name] != value:
            fail(f"requests.{name} is {requests[name]}, and the run expects {value}")
    if data["statusCodeDistribution"] != {str(status): count}:
        fail(f"statusCodeDistribution is {data['statusCodeDistribution']}")
    if data["errorDistribution"] != {}:
        fail(f"errorDistribution is {data['errorDistribution']}")
    if data["summary"]["successRate"] != 1.0:
        fail(f"successRate is {data['summary']['successRate']}")
    if own["limit"] not in ("tool", "server", "none"):
        fail(f"limit is {own['limit']}")
    percentiles = data["latencyPercentiles"]
    if not 0.0 < percentiles["p50"] <= percentiles["p99"] <= percentiles["p99.9"] <= data["summary"]["slowest"]:
        fail(f"the latency percentiles are not in order: {percentiles}")
