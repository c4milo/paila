"""The helpers that each check of tools/run_check.py and tools/run_check_ends.py reads: a failure,
INV-1, the floor of a response's time from its send, and a run whose requests were each answered
with one status."""

import sys

# The causes a request may end for with no response (docs/design.md §11.1).
CAUSES = {"refused", "reset", "closed", "malformed", "invalid", "too_large", "queue full", "no response"}
# The least time from a send instant to the end of its response, in seconds: the first counter of
# a histogram holds the values under it. The send instant is read before the request's bytes go to
# the kernel (docs/design.md §7), and the response ends after they arrive. A TCP round trip of 64
# bytes on the loopback took 4.2 µs at least, with each end polling its socket and no HTTP, so no
# server answers in less (measured on 2026-12-20 in a container: 4 cores of a 2.3 GHz Xeon).
FROM_SEND_FLOOR = 0.000001
# A histogram's counters are 1 µs wide up to 2,047 µs, and each names its upper bound
# (docs/design.md §8). So each value of such a counter is at least its bound less the width.
COUNTER_WIDTH = 0.000001
LINEAR_MAX = 0.002047


def fail(message):
    print(f"run_check.py: {message}")
    sys.exit(1)


def above_floor(data):
    """No response ended less than FROM_SEND_FLOOR after its send instant, and so none less than
    that after its planned instant, which is at or before the send instant. A response that ends
    inside the system call that sent its request, and takes the reading from before that call,
    reads 0. Each latency also holds its time from the send, since both end at one reading."""
    histograms = data["paila"]["histograms"]
    for name, instant in (("fromSend", "send"), ("latency", "planned")):
        under = sum(count for bound, count in histograms[name] if bound < FROM_SEND_FLOOR)
        if under:
            fail(f"{under} responses ended under {FROM_SEND_FLOOR * 1e6:g} µs after their {instant} instant, before their request left")
    first = min((bound for bound, count in histograms["fromSend"] if count), default=LINEAR_MAX)
    fastest = data["summary"]["fastest"]
    if first < LINEAR_MAX and fastest < first - COUNTER_WIDTH:
        fail(f"the fastest latency, {fastest} s, is under the least time from a send, {first - COUNTER_WIDTH:.6f} s or more")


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
    above_floor(data)
