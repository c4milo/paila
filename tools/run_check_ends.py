"""The checks of runs whose requests end with no answer or with a failure (decisions 10, 21, 26
and 27): a timeout, a server that closes connections, a server that answers nothing, a queue past
its bound, and a server that ends in a run's middle. tools/run_check.py calls them.
"""

from run_check_common import CAUSES, all_answered, fail, invariant

# The least total time of the overload run: its plan of 1 s, and most of its drain of 5 s.
DRAIN_TOTAL_MIN = 4.0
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
