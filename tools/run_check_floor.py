"""Holds the run of tools/run_check_floor.sh to the floor of a response's time from its send
instant (docs/design.md §7), and to INV-1.

    python3 tools/run_check_floor.py <json> <protocol>

The run loads many connections at a high rate, so a tick hands the kernel the sends of many
requests in one system call. That call can last longer than a round trip on the loopback, and a
response can come back inside it. A response that takes the reading from the start of that tick
reads the send instant of its own request, and its time from its send reads 0. So the worker reads
the clock again after a tick that returned events (decision 36). paila 0.4.0 did not, and this run
read 3 to 343 such responses in each ReleaseSafe round. In a Debug build it read none, and the
other runs of tools/run_check.sh read 1 to 3 in some rounds.
"""

import json
import pathlib
import sys

from run_check_common import above_floor, fail, invariant

STATUS_OK = "200"


def floor(data, protocol):
    """Each response ended 1 µs or more after its send instant, and each answered request is in
    both histograms, so none leaves the floor unread. The run may refuse requests or leave them
    unanswered, as a Debug build does at this rate."""
    own = data["paila"]
    invariant(own)
    if own["protocol"] != protocol:
        fail(f"the run spoke {own['protocol']}, and the check asked for {protocol}")
    answered = own["requests"]["answered"]
    if answered == 0 or data["statusCodeDistribution"] != {STATUS_OK: answered}:
        fail(f"{answered} requests answered, with the statuses {data['statusCodeDistribution']}")
    for name in ("fromSend", "latency"):
        counted = sum(count for _, count in own["histograms"][name])
        if counted != answered:
            fail(f"the {name} histogram holds {counted} values for {answered} answered requests")
    above_floor(data)


def main():
    floor(json.loads(pathlib.Path(sys.argv[1]).read_text()), sys.argv[2])


if __name__ == "__main__":
    main()
