"""The ladder runs of tools/run_check.sh (decision 34): each step that ran, the step that the output
reports, and the rows of each step."""

import time

from run_check_common import fail, invariant

# The members of a step's requests, which the run's own requests hold too.
STEP_REQUESTS = ("planned", "answered", "failed", "refused", "unanswered", "queued")


def outcome(step, ladder, last):
    """What a step that ran reads: `held`, `-` with no bound, or the rule that stopped the ladder."""
    if step["held"] is None:
        return "-"
    if step["held"]:
        return "held"
    if not last:
        fail(f"the step of {step['rate']} req/s did not hold, and a step ran after it")
    return ladder["stoppedBy"]


def outcomes_agree(ran, expected, build):
    """The steps read what the check expects. The verdict judges the tool first, so a step that
    breaks a rule may read `tool`: its few sends that found a free connection leave late on a
    busy machine. A Debug build spends about 190 µs of its own on each send, so there the verdict
    may name the tool at any step. Each ends the ladder."""
    if ran == expected:
        return True
    if not ran or ran[-1] != "tool" or len(ran) > len(expected) or ran[:-1] != expected[: len(ran) - 1]:
        return False
    return build != "ReleaseSafe" or expected[len(ran) - 1] not in ("held", "-")


def stopped_by(ladder, ran):
    """`stoppedBy` names the rule of the last step that ran, `last` when each held, and nothing
    with no bound."""
    if ladder["bound"] is None:
        return None
    return "last" if ran[-1] == "held" else ran[-1]


def step_holds(step, rate, seconds, bound):
    """A step planned `rate` a second for `seconds`, its requests each ended in one way, and a step
    that held answered each one under 400 and under the bound."""
    requests = step["requests"]
    if step["rate"] != rate or step["seconds"] != seconds or requests["planned"] != rate * seconds:
        fail(f"a step of {step['rate']} req/s for {step['seconds']} s planned {requests['planned']} requests")
    invariant({"requests": dict(requests, sent=requests["answered"])})
    if not step["held"]:
        return
    if requests["answered"] != requests["planned"] or not step["statusUnder400"] or step["limit"] == "tool":
        fail(f"the step of {rate} req/s held with {requests}, statusUnder400 {step['statusUnder400']}, limit {step['limit']}")
    measured = step["latencyPercentiles"].get(bound["percentile"])
    if measured is not None and measured > bound["seconds"]:
        fail(f"the step of {rate} req/s held with a {bound['percentile']} of {measured} s past {bound['seconds']} s")


# The seconds a step may start past the step before it, its drain and its seconds: the main
# thread's polls and the workers' start margin. The first step's warm-up is less than either.
STEP_GAP_MAX = 0.5

# The members of a step that the run writes under the same names (decision 34 as amended). Each
# member of `paila`'s but `workerCpu`, whose share is of the same seconds.
OWN_MEMBERS = ("sendLatenessNotQueuedPercentiles", "limitSignals", "workerCpu")


def own_figures(step, workers):
    """A step's statuses count its answered requests, and its causes its failed and refused ones
    at least. Its own send lateness and its verdict's shares describe its plan, and each worker
    names its CPU time."""
    requests = step["requests"]
    if sum(step["statusCodeDistribution"].values()) != requests["answered"]:
        fail(f"the step of {step['rate']} req/s counts {step['statusCodeDistribution']} for {requests['answered']} answers")
    if sum(step["errorDistribution"].values()) < requests["failed"] + requests["refused"]:
        fail(f"the step of {step['rate']} req/s counts {step['errorDistribution']} for {requests}")
    if step["limitSignals"]["sentNotQueued"] > requests["planned"] or len(step["workerCpu"]) != workers:
        fail(f"the step of {step['rate']} req/s holds {step['limitSignals']} and {step['workerCpu']}")
    lateness = step["sendLatenessNotQueuedPercentiles"]
    if not lateness["p50"] <= lateness["p99"] <= lateness["p99.9"] <= lateness["max"]:
        fail(f"the step of {step['rate']} req/s has the own lateness {lateness}")


# The parts of a million of each percentile that a step writes, as the histogram counts a rank.
PERCENTILE_PARTS = {"p50": 500_000, "p99": 990_000, "p99.9": 999_000}


def latency_counters(step):
    """A step's latency histogram counts its answered requests in counters whose bounds rise, and
    each percentile of the step is in the counter that holds its rank (decision 34 as amended on
    2026-12-20)."""
    counters = step["histograms"]["latency"]
    answered = step["requests"]["answered"]
    bounds = [bound for bound, _ in counters]
    if sum(count for _, count in counters) != answered or bounds != sorted(set(bounds)):
        fail(f"the step of {step['rate']} req/s counts {answered} answers in the latency counters {counters[:3]}...")
    if any(count <= 0 for _, count in counters):
        fail(f"the step of {step['rate']} req/s writes a latency counter with no value")
    for name, parts in PERCENTILE_PARTS.items():
        rank = (answered * parts + 999_999) // 1_000_000
        running = 0
        before = 0.0
        for bound, count in counters:
            running += count
            if running >= rank:
                break
            before = bound
        measured = step["latencyPercentiles"][name]
        if answered and not before < measured <= bound:
            fail(f"the step of {step['rate']} req/s has a {name} of {measured} s outside its counter, {before} to {bound} s")


def instants(own, steps):
    """Each step starts after the step before it has run its seconds and drained, and soon after,
    after the program started and before now, on the system's clock. `started` is after the
    warm-up, so the first step's warm-up adds no gap."""
    started = [step["started"] for step in steps]
    if not own["environment"]["started"] <= started[0] or started[-1] > time.time():
        fail(f"the steps start at {started}, and the program at {own['environment']['started']}")
    for before, after in zip(steps, steps[1:]):
        if after["started"] < before["started"] + before["seconds"]:
            fail(f"the step of {after['rate']} req/s starts at {after['started']}, inside the step before it")
        if after["started"] > before["started"] + before["seconds"] + before["drainSeconds"] + STEP_GAP_MAX:
            fail(f"the step of {after['rate']} req/s starts at {after['started']}, long after the step before it")


def reported_figures(data, step):
    """The step that the output reports holds the run's statuses, causes and own figures."""
    own = data["paila"]
    for name in ("statusCodeDistribution", "errorDistribution"):
        if step[name] != data[name]:
            fail(f"{name} is {data[name]}, and the step reported holds {step[name]}")
    for name in OWN_MEMBERS:
        if step[name] != own[name]:
            fail(f"{name} is {own[name]}, and the step reported holds {step[name]}")
    if step["histograms"]["latency"] != own["histograms"]["latency"]:
        fail(f"the step reported holds a latency histogram that is not the run's: {step['histograms']['latency'][:3]}...")


def reported(data, ladder, ran):
    """oha's members and `paila`'s own describe the highest step held, or the first (rule 8)."""
    own = data["paila"]
    steps = ladder["steps"]
    held = [index for index, outcome_read in enumerate(ran) if outcome_read == "held"]
    index = held[-1] if held else 0
    if ladder["reported"] != steps[index]["rate"] or own["rate"] != steps[index]["rate"]:
        fail(f"the output reports {ladder['reported']} and rate {own['rate']}, and the step is {steps[index]['rate']}")
    if ladder["highestHeld"] != (steps[index]["rate"] if held else None):
        fail(f"highestHeld is {ladder['highestHeld']} for the steps {ran}")
    for name in STEP_REQUESTS:
        if own["requests"][name] != steps[index]["requests"][name]:
            fail(f"requests.{name} is {own['requests'][name]}, and the step reported holds {steps[index]['requests'][name]}")
    reported_figures(data, steps[index])


def rows_of_steps(own, steps):
    """`perSecond` holds each step's seconds, the first step's warm-up first, and the rows of a
    step add up to its requests. `warmup` describes the step reported, so the rows tell the
    first step's warm-up."""
    rows = own["perSecond"]
    warmup_seconds = sum(1 for row in rows if row["warmup"])
    if own["ladder"]["reported"] == steps[0]["rate"] and warmup_seconds != own["warmup"]["seconds"]:
        fail(f"{warmup_seconds} warm-up rows, and the first step reports {own['warmup']['seconds']} s")
    for index, step in enumerate(steps):
        held = [row for row in rows if row["step"] == index]
        warm = warmup_seconds if index == 0 else 0
        if [row["second"] for row in held] != list(range(1, warm + step["seconds"] + 1)):
            fail(f"step {index} has the rows {[row['second'] for row in held]}")
        if [row["warmup"] for row in held] != [True] * warm + [False] * step["seconds"]:
            fail(f"step {index} marks the warm-up rows {[row['warmup'] for row in held]}")
        for name in STEP_REQUESTS:
            if sum(row[name] for row in held if not row["warmup"]) != step["requests"][name]:
                fail(f"the rows of step {index} do not add up to its {name}, {step['requests'][name]}")
    in_order = [row["step"] for row in rows] == sorted(row["step"] for row in rows)
    if not in_order or len(rows) != sum(step["seconds"] for step in steps) + warmup_seconds:
        fail(f"perSecond holds the steps {[row['step'] for row in rows]}")


def laddered(data, rates, expected, connections):
    """A ladder of `rates` whose steps read `expected` on the connections of the preamble."""
    own = data["paila"]
    ladder = own["ladder"]
    if ladder is None:
        fail("a run of several rates wrote no ladder")
    if own["connectionsOpened"] != {"atStart": connections, "afterStart": 0}:
        fail(f"connectionsOpened is {own['connectionsOpened']}: the steps did not keep the connections")
    steps = ladder["steps"]
    ran = [outcome(step, ladder, index + 1 == len(steps)) for index, step in enumerate(steps)]
    if not outcomes_agree(ran, expected, own["environment"]["build"]):
        fail(f"the steps read {ran}, and the check expects {expected}")
    if ladder["stoppedBy"] != stopped_by(ladder, ran) or (ladder["bound"] is None) != (expected[0] == "-"):
        fail(f"stoppedBy is {ladder['stoppedBy']} and the bound {ladder['bound']} for the steps {ran}")
    for step, rate in zip(steps, rates):
        step_holds(step, rate, own["seconds"], ladder["bound"] or {"percentile": "", "seconds": 0})
        own_figures(step, own["workers"])
        latency_counters(step)
    instants(own, steps)
    reported(data, ladder, ran)
    rows_of_steps(own, steps)
