"""Holds the JSON of one paila run to checks of docs/design.md §14 (tools/run_check.sh).

    python3 tools/run_check.py plain <json> <requests> <connections> <protocol>
    python3 tools/run_check.py status <json> <requests> <status>
    python3 tools/run_check.py stall <json> <requests> <connections>
    python3 tools/run_check.py dies <json> <requests> <connections>
    python3 tools/run_check.py workers <json> <requests> <connections>
    python3 tools/run_check.py halves <json> <requests> <status>
    python3 tools/run_check.py overload <json> <requests> <connections>
    python3 tools/run_check.py streams <json> <requests> <connections>
    python3 tools/run_check.py datagrams <json> <requests> <connections> <before> <after>
    python3 tools/run_check.py batches <json> <requests> <status> <before> <after>
    python3 tools/run_check.py placed <json> <requests> <core> <cores of each thread>
    python3 tools/run_check.py warmed <json> <requests> <requests of the warm-up>
    python3 tools/run_check.py posted <json> <requests> <status> <method>
    python3 tools/run_check.py timed-out <json> <requests> <timeout in seconds>
    python3 tools/run_check.py reconnected <json> <requests> <connections>
    python3 tools/run_check.py unanswered <json> <requests> 0
    python3 tools/run_check.py woke <json> <requests> <1 with --busy-poll, else 0>
    python3 tools/run_check.py patterned <json> <pattern[/seed]> <requests of each second, with commas>
    python3 tools/run_check.py same-plan <json> <json of a second run>

`plain` is a run against a server that never stalls: each request gets 200. `status` is a run
whose requests each get one other status. `dies` is a run whose server ends in its middle. `stall` is check 2: the server stops for 50 ms once a
second, so the latency from the plan holds each stall, and the latency from each send does not.
`datagrams` is an h3 run on Linux between two readings of the kernel's counters: the UDP
datagrams delivered, the UDP datagrams sent, and the IP packets that carried ECT(0). `batches`
is an h3 run past the server's rate whose requests each fill most of a datagram, between two
such readings.
"""

import json
import os
import pathlib
import sys

# The stall of tools/run_check.sh, in seconds, and the bounds check 2 holds a run to. 5% of the
# plan falls in a stall, so the p99 from the plan is in the last 10 ms of one, and the p99 from
# each send is not in one at all.
STALL = 0.050
P99_FROM_PLAN_MIN = 0.030
P999_FROM_PLAN_MIN = 0.040
P99_FROM_SEND_MAX = 0.010
# The least total time of the overload run: its plan of 1 s, and most of its drain of 5 s.
DRAIN_TOTAL_MIN = 4.0
# The least share of an h3 run's delivered datagrams that carry ECT(0), when both ends mark
# theirs. A client that marks none leaves the share at a half or under.
ECT0_SHARE_MIN = 0.9
# The least count of marked packets for each datagram the kernel delivers, in a run whose
# requests go out as batches. The kernel counts each segment of a batch as a packet, and it
# delivers a whole batch to the server as one datagram. A client that sends each datagram in a
# call of its own leaves the two counts alike.
BATCH_SEGMENTS_MIN = 2
# The share by which a second of random instants may differ from the rate: a second of a
# Poisson process at 1,000 req/s has a spread of about 32 requests, so 10% is about 3 of them.
RANDOM_ROW_SPREAD = 0.1
# How far past its timeout a response from the send may come: the scan's tenth, and the run's
# own lateness (decision 26).
TIMEOUT_SLACK = 1.5
# The least latency from the plan of the slowest answered request in the run with a timeout:
# the queue holds requests through the stall of 300 ms, and they are answered after it.
SLOWEST_OF_TIMEOUT_RUN = 0.2
# The most requests that time out in that run. Each of its 2 streams ends a request about each
# 100 ms of a stall, in 2 or 3 stalls, and over h11 each end closes the connection, whose next
# request then waits for a new one: 8 to 26 in the container. A timeout from the plan ends a
# request of the queue at each scan, about 80.
TIMEOUTS_MAX = 50
# The responses of a connection of tools/closing_server.py.
CLOSING_RESPONSES = 50
# Decision 28: at a low rate the p50 of the tool's own lateness stays under the verdict's limit
# in a ReleaseSafe build, and a worker's CPU share passes half only where it busy-polls. A Debug
# build spends about 190 µs of its own on each send, measured on 2026-12-02, so the limit holds a
# ReleaseSafe build alone: `zig build h11-check -Drelease`.
WOKE_LATENESS_P50_MAX = 0.000100
BUSY_POLL_SHARE_MIN = 0.5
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


def plain(data, count, connections, protocol):
    all_answered(data, count, 200)
    own = data["paila"]
    if own["protocol"] != protocol:
        fail(f"the run spoke {own['protocol']}, and the check asked for {protocol}")
    opened = own["connectionsOpened"]
    if opened != {"atStart": connections, "afterStart": 0}:
        fail(f"connectionsOpened is {opened} for {connections} connections that stay open")
    if own["preamble"]["requests"] != connections or own["connections"] != connections:
        fail(f"the preamble sent {own['preamble']['requests']} requests on {own['connections']} connections")
    if not 1 <= own["workers"] <= connections or len(own["workerCpu"]) != own["workers"]:
        fail(f"{own['workers']} workers ran {connections} connections")
    recorded(own)
    rows_add_up(data)
    # The run reached its rate: each request ended inside the plan's time and a little more.
    if not 0.9 * own["rate"] <= data["summary"]["requestsPerSec"] <= 1.01 * own["rate"]:
        fail(f"requestsPerSec is {data['summary']['requestsPerSec']} at a rate of {own['rate']}")


def rows_add_up(data):
    """The rows of each second, and the histograms, hold what the totals hold (decision 23)."""
    own = data["paila"]
    rows = own["perSecond"]
    warm = [row for row in rows if row["warmup"]]
    measured = [row for row in rows if not row["warmup"]]
    if len(warm) != own["warmup"]["seconds"] or len(measured) != own["seconds"] or [row["second"] for row in rows] != list(range(1, len(rows) + 1)):
        fail(f"{len(warm)} warm-up rows and {len(measured)} measured ones for {own['warmup']['seconds']} s and {own['seconds']} s")
    if any(row["warmup"] for row in rows[len(warm):]):
        fail("a warm-up row follows a measured one")
    for name in ("planned", "answered", "failed", "refused", "unanswered"):
        if sum(row[name] for row in measured) != own["requests"][name] or sum(row[name] for row in warm) != own["warmup"]["requests"][name]:
            fail(f"the rows' {name} do not add up to {own['requests'][name]} and {own['warmup']['requests'][name]}")
    if sum(row["queued"] for row in measured) != own["requests"]["queued"]:
        fail(f"the rows' queued do not add up to {own['requests']['queued']}")
    counted = sum(count for _, count in own["histograms"]["latency"])
    if counted != own["requests"]["answered"]:
        fail(f"the latency histogram holds {counted} values for {own['requests']['answered']} answered requests")
    bounds = [bound for bound, _ in own["histograms"]["latency"]]
    if bounds != sorted(bounds) or (bounds and bounds[-1] < data["summary"]["slowest"]):
        fail(f"the latency histogram's bounds do not rise to the slowest value: {bounds[-3:]}")
    if measured and max(row["latencyMax"] for row in measured) != data["summary"]["slowest"]:
        fail(f"no measured row holds the slowest latency, {data['summary']['slowest']}")


def warmed(data, count, warmup_count):
    """A run with a warm-up: its requests are answered, and count in the warm-up alone."""
    all_answered(data, count, 200)
    rows_add_up(data)
    own = data["paila"]
    expected = {"planned": warmup_count, "answered": warmup_count, "failed": 0, "refused": 0, "unanswered": 0}
    if own["warmup"]["requests"] != expected:
        fail(f"warmup.requests is {own['warmup']['requests']}, and the run expects {expected}")
    # The total leaves the warm-up out: it runs from the first measured second.
    if not own["seconds"] <= data["summary"]["total"] < own["seconds"] + 0.5:
        fail(f"total is {data['summary']['total']} s for {own['seconds']} measured seconds")


def posted(data, count, status, method):
    """A run whose requests carry a method, two headers and a body (decision 24): the server's
    route answers `status`, and the output says what each request carried."""
    all_answered(data, count, status)
    own = data["paila"]
    if own["method"] != method or own["headers"] != 2 or own["bodyBytes"] != len("the body of the check"):
        fail(f"the output says {own['method']}, {own['headers']} headers and {own['bodyBytes']} bytes")
    # The preamble sends the request of the plan, so each connection passed it with that method.
    if own["preamble"]["requests"] != own["connections"]:
        fail(f"the preamble sent {own['preamble']['requests']} requests on {own['connections']} connections")


def patterned(data, name, rows_expected):
    """A run of one pattern (decision 25): each request answered, and each second's row holds
    the requests that the pattern planned in it."""
    own = data["paila"]
    planned = sum(rows_expected)
    all_answered(data, planned, 200)
    rows_add_up(data)
    # A random pattern is named with its seed, as `random/7`: the output must name both.
    name, _, seed = name.partition("/")
    if own["pattern"]["name"] != name or (seed and own["pattern"].get("seed") != int(seed)):
        fail(f"the pattern is {own['pattern']}, and the run asked for {name} {seed}")
    rows = [row["planned"] for row in own["perSecond"]]
    if name == "random":
        # A Poisson process at 1,000 req/s plans about 1,000 a second.
        if any(abs(count - expected) > RANDOM_ROW_SPREAD * expected for count, expected in zip(rows, rows_expected)):
            fail(f"the rows of random instants are {rows}, far from {rows_expected}")
    elif rows != rows_expected:
        fail(f"the rows are {rows}, and the pattern plans {rows_expected}")


def same_plan(first, second):
    """Two runs of one seed plan the same requests in each second (decision 25)."""
    rows = [[row["planned"] for row in data["paila"]["perSecond"]] for data in (first, second)]
    if rows[0] != rows[1] or first["paila"]["pattern"] != second["paila"]["pattern"]:
        fail(f"two runs of one seed planned {rows[0]} and {rows[1]}")


def timed_out(data, count, timeout):
    """A run against a server that stops for 300 ms each second, with a timeout (decision 26):
    the requests that the stall holds end `timeout`, and no response from a send is later than
    the timeout and its scan."""
    own = data["paila"]
    invariant(own)
    timeouts = data["errorDistribution"].get("timeout", 0)
    if timeouts == 0 or own["requests"]["failed"] != timeouts or own["requests"]["planned"] != count:
        fail(f"{timeouts} requests timed out, and the run ended {own['requests']}")
    if own["timeout"] != timeout or own["fromSendPercentiles"]["max"] > TIMEOUT_SLACK * timeout:
        fail(f"timeout is {own['timeout']}, and a response from its send took {own['fromSendPercentiles']['max']} s")
    # A timeout counts from the send: a request that waited in the queue through a stall is
    # answered after it, so its latency from the plan passes the timeout.
    if data["summary"]["slowest"] <= SLOWEST_OF_TIMEOUT_RUN:
        fail(f"no answered request waited past the timeout: the slowest took {data['summary']['slowest']} s")
    # A stream ends at most one request each timeout through a stall.
    if timeouts > TIMEOUTS_MAX:
        fail(f"{timeouts} requests timed out: a timeout counts from the send, not from the plan")


def reconnected(data, count, connections):
    """A run against a server that closes each connection after 50 responses (decision 26): each
    request is answered, on connections that the clients opened again."""
    all_answered(data, count, 200)
    own = data["paila"]
    opened = own["connectionsOpened"]
    if opened["atStart"] != connections or opened["afterStart"] < count // CLOSING_RESPONSES - connections:
        fail(f"connectionsOpened is {opened} for {count} requests over {connections} connections")
    # A request that found its connection closed waited for the server, not for the tool
    # (decision 21): the verdict counts it with the waits.
    signals = own["limitSignals"]
    if signals["waited"] <= own["requests"]["queued"] + own["requests"]["refused"]:
        fail(f"no request waited for a new connection: {signals}, {own['requests']}")


def unanswered(data, count):
    """A run whose server answered no request of the plan (decision 27): each request timed out,
    and the report says so."""
    own = data["paila"]
    invariant(own)
    if own["requests"]["answered"] != 0 or data["errorDistribution"].get("timeout", 0) != count:
        fail(f"the run ended {own['requests']} with {data['errorDistribution']}")
    # Each timeout closes its connection, so each later send waits for a new one or in the queue:
    # only the first request of each connection is the tool's own send (decision 21).
    signals = own["limitSignals"]
    if signals["sentNotQueued"] > own["connectionsOpened"]["atStart"] or signals["waited"] < count // 2:
        fail(f"the tool's own sends include waits for a connection: {signals}")


def woke(data, count, busy_poll):
    """A run at a low rate (decision 28): each send leaves on time, since a worker's timed wait
    ends before each planned instant, and a worker holds its core only under --busy-poll."""
    all_answered(data, count, 200)
    own = data["paila"]
    lateness = own["sendLatenessNotQueuedPercentiles"]["p50"]
    if own["environment"]["build"] == "ReleaseSafe" and lateness > WOKE_LATENESS_P50_MAX:
        fail(f"at a low rate the p50 of the tool's own lateness is {lateness} s")
    shares = [worker["share"] for worker in own["workerCpu"]]
    if (min(shares) >= BUSY_POLL_SHARE_MIN) != busy_poll:
        fail(f"the workers' CPU shares are {shares}, and --busy-poll is {busy_poll}")


def recorded(own):
    """The output writes what the verdict read, and how the number was made (decisions 21, 22)."""
    signals = own["limitSignals"]
    if signals["lateNotQueued"] > signals["sentNotQueued"] or not 0.0 <= signals["lateShare"] <= 1.0:
        fail(f"limitSignals do not add up: {signals}")
    named = "tool" if signals["lateShare"] >= signals["lateShareMax"] else "server" if signals["waitedShare"] >= signals["waitedShareMax"] else "none"
    if own["limit"] != named:
        fail(f"limit is {own['limit']}, and its signals name {named}: {signals}")
    # A request waits for a new connection only where a client opened one after the start
    # (decision 21): with none, the waits are the queue's and the refusals.
    requests = own["requests"]
    if own["connectionsOpened"]["afterStart"] == 0 and signals["waited"] != requests["queued"] + requests["refused"]:
        fail(f"no connection opened after the start, and waited is {signals['waited']}: {requests}")
    environment = own["environment"]
    if environment["build"] not in ("Debug", "ReleaseSafe") or environment["cores"] < 1 or environment["started"] < 1_735_689_600:
        fail(f"environment is {environment}")
    if "-q" not in environment["arguments"] or "-z" not in environment["arguments"]:
        fail(f"environment.arguments is not the command line: {environment['arguments']}")
    # The build's line on stderr, which the script kept beside the JSON when it kept one.
    kept = pathlib.Path(os.environ.get("PAILA_STDERR", ""))
    if kept.is_file() and (environment["build"] != "ReleaseSafe") != ("build: its numbers are no measurement" in kept.read_text()):
        fail(f"a {environment['build']} build, and stderr is {kept.read_text()!r}")


def placed(data, count, core, held):
    """A run under `--cpus <core>`: one worker for its connections, and one thread of the
    program held to the core."""
    plain(data, count, data["paila"]["connections"], data["paila"]["protocol"])
    if data["paila"]["connections"] < 2:
        fail("the run under --cpus has one connection, so it shows no count of workers")
    if data["paila"]["environment"]["workerCores"] != [core] or data["paila"]["workers"] != 1:
        fail(f"workerCores is {data['paila']['environment']['workerCores']} with {data['paila']['workers']} workers")
    if str(core) not in held.split():
        fail(f"no thread was held to core {core} alone: the threads' cores were {held!r}")


def stall(data, count, connections):
    all_answered(data, count, 200)
    own = data["paila"]
    from_plan = data["latencyPercentiles"]
    from_send = own["fromSendPercentiles"]
    if from_plan["p99"] < P99_FROM_PLAN_MIN or from_plan["p99.9"] < P999_FROM_PLAN_MIN:
        fail(f"the latency from the plan does not hold the stall of {STALL} s: {from_plan}")
    if from_send["p99"] > P99_FROM_SEND_MAX:
        fail(f"the latency from each send holds the stall: {from_send}")
    # The send lateness holds the time in the queue, and the lateness of the requests that did
    # not wait holds none of it.
    if own["sendLatenessPercentiles"]["p99"] < P99_FROM_PLAN_MIN:
        fail(f"the send lateness does not hold the queue's wait: {own['sendLatenessPercentiles']}")
    if own["sendLatenessNotQueuedPercentiles"]["p99"] > P99_FROM_SEND_MAX:
        fail(f"the lateness of the requests not queued holds a wait: {own['sendLatenessNotQueuedPercentiles']}")
    if own["requests"]["queued"] == 0 or own["queueWaitPercentiles"]["max"] < P99_FROM_PLAN_MIN:
        fail(f"no request waited in the queue for a stall: {own['requests']}, {own['queueWaitPercentiles']}")
    # The verdict's signals count the requests that waited, whatever side it names (decision 21).
    if own["limitSignals"]["waited"] < own["requests"]["queued"] or own["limitSignals"]["waitedShare"] <= 0.0:
        fail(f"the verdict's signals count no wait: {own['limitSignals']}")
    # The server stalls once a second, so the row of each second holds a stall (decision 23).
    stalled = [row for row in own["perSecond"] if row["latencyMax"] >= P99_FROM_PLAN_MIN]
    if len(stalled) < len(own["perSecond"]) - 1:
        fail(f"{len(stalled)} of {len(own['perSecond'])} rows hold a stall: {[row['latencyMax'] for row in own['perSecond']]}")
    if own["connections"] != connections:
        fail(f"the run used {own['connections']} connections")


def streams(data, count, connections):
    """Each stall leaves the streams of a connection in flight: over 0.1% of the requests."""
    all_answered(data, count, 200)
    own = data["paila"]
    from_send = own["fromSendPercentiles"]
    if own["connections"] != connections or own["streams"] <= 1:
        fail(f"the run used {own['connections']} connections of {own['streams']} streams")
    if from_send["p99.9"] < P99_FROM_PLAN_MIN:
        fail(f"a stall did not leave the connection's streams in flight: {from_send}")
    if from_send["p99"] > P99_FROM_SEND_MAX:
        fail(f"the p99 from each send holds the stall: {from_send}")


def workers(data, count, connections):
    """A run that asks for more workers than the machine has cores runs one a core at most."""
    all_answered(data, count, 200)
    own = data["paila"]
    cores = len(os.sched_getaffinity(0))
    if own["workersAsked"] != connections or not 1 <= own["workers"] <= min(cores, connections):
        fail(f"{own['workers']} workers ran on {cores} cores, with {own['workersAsked']} asked")
    if own["preamble"]["requests"] != connections:
        fail(f"the preamble sent {own['preamble']['requests']} requests on {connections} connections")


def halves(data, count, other):
    """The run asked for two URLs in turn: half of the responses are 200, and half `other`."""
    own = data["paila"]
    invariant(own)
    if own["requests"]["answered"] != count:
        fail(f"{own['requests']['answered']} of {count} requests were answered")
    if data["statusCodeDistribution"] != {"200": count // 2, str(other): count // 2}:
        fail(f"statusCodeDistribution is {data['statusCodeDistribution']}")


def overload(data, count, connections):
    """The rate is far past the connection: the queue refuses, and the drain leaves requests."""
    own = data["paila"]
    invariant(own)
    requests = own["requests"]
    if requests["planned"] != count or own["connections"] != connections:
        fail(f"the run planned {requests['planned']} requests on {own['connections']} connections")
    if requests["answered"] == 0 or requests["refused"] == 0 or requests["unanswered"] == 0:
        fail(f"the run does not show a full queue and a drain with requests left: {requests}")
    errors = data["errorDistribution"]
    if errors.get("queue full") != requests["refused"] or errors.get("no response") != requests["unanswered"]:
        fail(f"the causes {errors} do not name the requests {requests}")
    if requests["queued"] < requests["unanswered"] or requests["failed"] != 0:
        fail(f"the requests left were not all queued ones: {requests}")
    if data["summary"]["successRate"] >= 0.5 or own["limit"] == "none":
        fail(f"successRate is {data['summary']['successRate']} and the limit is {own['limit']}")
    # The responses went on to the drain's end, which the total time holds.
    if data["summary"]["total"] < DRAIN_TOTAL_MIN:
        fail(f"the total time, {data['summary']['total']} s, does not hold the drain")


def dies(data, count, connections):
    """The server ended in the middle of the run: some requests were answered, and each other one
    ended with a named cause."""
    own = data["paila"]
    invariant(own)
    requests = own["requests"]
    if requests["planned"] != count or own["connections"] != connections:
        fail(f"the run planned {requests['planned']} requests on {own['connections']} connections")
    lost = requests["failed"] + requests["refused"] + requests["unanswered"]
    if requests["answered"] == 0 or lost == 0:
        fail(f"the run does not show the server's end: {requests}")
    if data["statusCodeDistribution"] != {"200": requests["answered"]}:
        fail(f"statusCodeDistribution is {data['statusCodeDistribution']}")
    named = sum(data["errorDistribution"].values())
    if named != lost or not set(data["errorDistribution"]) <= CAUSES:
        fail(f"the causes {data['errorDistribution']} do not name the {lost} requests with no response")
    if data["summary"]["successRate"] >= 1.0 or own["limit"] == "none":
        fail(f"successRate is {data['summary']['successRate']} and the limit is {own['limit']}")
    # Each request refused at its connect found its connection closed, so it waited for the
    # server (decision 21), whatever side the verdict names first.
    refused_at_connect = data["errorDistribution"].get("refused", 0)
    if own["limitSignals"]["waited"] < refused_at_connect:
        fail(f"{refused_at_connect} requests were refused at a connect, and waited is {own['limitSignals']['waited']}")


def datagrams(data, count, connections, before, after):
    """The UDP sockets of h3 do what colibri's own client does (docs/decisions.md, decision 20)."""
    plain(data, count, connections, "h3")
    delivered, sent, marked = (later - earlier for earlier, later in zip(before, after))
    # RFC 9000 §13.4: each end marks its datagrams ECT(0), the client's among them.
    if marked < ECT0_SHARE_MIN * delivered:
        fail(f"{marked} packets carried ECT(0), and the kernel delivered {delivered} datagrams")
    # The server sends its handshake as one batch of datagrams. A socket that coalesces takes
    # the batch as one datagram. For one that does not, the kernel cuts the batch, and delivers
    # two datagrams more for each connection than the two ends sent.
    if delivered - sent >= connections:
        fail(f"the kernel delivered {delivered} datagrams and the two ends sent {sent}: no socket coalesced")


def batches(data, count, status, before, after):
    """The client sends the datagrams of one turn as one batch (docs/decisions.md, decision 20)."""
    own = data["paila"]
    invariant(own)
    requests = own["requests"]
    if requests["planned"] != count or requests["answered"] == 0 or requests["failed"] != 0:
        fail(f"the run past the server's rate ended with {requests}")
    if set(data["statusCodeDistribution"]) != {str(status)}:
        fail(f"statusCodeDistribution is {data['statusCodeDistribution']}")
    delivered, _, marked = (later - earlier for earlier, later in zip(before, after))
    if marked < BATCH_SEGMENTS_MIN * delivered:
        fail(f"{marked} packets for {delivered} delivered datagrams: the client sent no batch of segments")


def main():
    mode, path = sys.argv[1], sys.argv[2]
    data = json.loads(pathlib.Path(path).read_text())
    # The two modes of decision 25 take no count of requests.
    if mode == "patterned":
        return patterned(data, sys.argv[3], [int(part) for part in sys.argv[4].split(",")])
    if mode == "same-plan":
        return same_plan(data, json.loads(pathlib.Path(sys.argv[3]).read_text()))
    # The mode of decision 26 takes a timeout in seconds.
    if mode == "timed-out":
        return timed_out(data, int(sys.argv[3]), float(sys.argv[4]))
    count, last = int(sys.argv[3]), int(sys.argv[4])
    if mode == "plain":
        plain(data, count, last, sys.argv[5])
    elif mode == "status":
        all_answered(data, count, last)
    elif mode == "stall":
        stall(data, count, last)
    elif mode == "dies":
        dies(data, count, last)
    elif mode == "workers":
        workers(data, count, last)
    elif mode == "halves":
        halves(data, count, last)
    elif mode == "overload":
        overload(data, count, last)
    elif mode == "streams":
        streams(data, count, last)
    elif mode == "unanswered":
        unanswered(data, count)
    elif mode == "woke":
        woke(data, count, last == 1)
    elif mode == "reconnected":
        reconnected(data, count, last)
    elif mode == "posted":
        posted(data, count, last, sys.argv[5])
    elif mode == "warmed":
        warmed(data, count, last)
    elif mode == "placed":
        placed(data, count, last, sys.argv[5])
    elif mode in ("datagrams", "batches"):
        counters = [[int(part) for part in reading.split()] for reading in sys.argv[5:7]]
        (datagrams if mode == "datagrams" else batches)(data, count, last, *counters)
    else:
        fail(f"unknown mode {mode}")


if __name__ == "__main__":
    main()
