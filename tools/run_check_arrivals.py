"""Holds the file of `stall_server --arrivals` to the paila run that the server answered
(tools/run_check_arrivals.sh).

    python3 tools/run_check_arrivals.py <json> <arrivals file> <requests> <connections> <seconds>

The file holds two u64, the count of arrivals and the count that the server did not keep, and then
two u64 for each arrival, its instant in nanoseconds and its connection, each in the machine's
byte order (tools/stall_server_arrivals.zig).
"""

import json
import pathlib
import struct
import sys

from run_check_common import all_answered, fail

STATUS_OK = 200
NANOSECONDS = 1_000_000_000
COUNTS = struct.Struct("=QQ")
# The planned arrivals span the run's seconds less one period. A slow machine stretches the span.
SPAN_LEAST, SPAN_MOST = 0.9, 1.5


def main():
    data = json.loads(pathlib.Path(sys.argv[1]).read_text())
    file = pathlib.Path(sys.argv[2]).read_bytes()
    requests, connections, seconds = int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5])
    all_answered(data, requests, STATUS_OK)
    preamble = data["paila"]["preamble"]["requests"]
    if len(file) < COUNTS.size:
        fail(f"the file of arrivals holds {len(file)} bytes, and no counts")
    kept, lost = COUNTS.unpack_from(file)
    if (kept, lost) != (requests + preamble, 0):
        fail(f"the server kept {kept} arrivals and lost {lost}, and the run sent {requests} requests after {preamble}")
    if len(file) != COUNTS.size * (1 + kept):
        fail(f"the file of arrivals holds {len(file)} bytes, and its count names {kept} arrivals")
    arrivals = list(COUNTS.iter_unpack(file[COUNTS.size :]))
    instants = [instant for instant, _ in arrivals]
    if instants != sorted(instants):
        fail("the arrivals are not in the order of their instants")
    opened = len({connection for _, connection in arrivals})
    if opened != connections:
        fail(f"the arrivals name {opened} connections, and the run opened {connections}")
    span = (instants[-1] - instants[preamble]) / NANOSECONDS
    if not SPAN_LEAST * seconds <= span <= SPAN_MOST * seconds:
        fail(f"the planned arrivals span {span:.3f} s, and the run lasts {seconds} s")


if __name__ == "__main__":
    main()
