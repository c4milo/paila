"""The planned instants that a pattern's flags define, written again from src/plan/pattern.zig
and src/plan/schedule.zig (decision 25), so the video can draw them.

A run writes no instant. It writes how many requests it planned in each second, and the recorder
holds what this module computes to those counts.
"""

import math

NS_PER_S = 1_000_000_000
MASK = (1 << 64) - 1
# SplitMix64, as `Gaps` in src/plan/pattern.zig draws it.
INCREMENT = 0x9E3779B97F4A7C15
MULTIPLIER_FIRST = 0xBF58476D1CE4E5B9
MULTIPLIER_SECOND = 0x94D049BB133111EB
FRACTION_BITS = 53


def requests(pattern, rate, seconds):
    """The requests of the plan: `Pattern.requests`."""
    name = pattern["name"]
    if name == "bursts":
        period_ns = round(pattern["burstPeriod"] * NS_PER_S)
        return ((seconds * NS_PER_S - 1) // period_ns + 1) * pattern["burstRequests"]
    if name == "ramp":
        return (pattern["rateStart"] + pattern["rateEnd"]) * seconds // 2
    return rate * seconds


def offset_ns(pattern, rate, seconds, index):
    """The time from the start to request `index`: `Pattern.offset_ns`."""
    name = pattern["name"]
    if name == "even":
        return index * NS_PER_S // rate
    if name == "bursts":
        return (index // pattern["burstRequests"]) * round(pattern["burstPeriod"] * NS_PER_S)
    first, last = float(pattern["rateStart"]), float(pattern["rateEnd"])
    if first == last:
        return int(index / first * NS_PER_S)
    slope = (last - first) / seconds
    root = math.sqrt(max(first * first + 2.0 * slope * index, 0.0))
    return int(min(max((root - first) / slope, 0.0), float(seconds)) * NS_PER_S)


def gaps(seed, worker, workers, rate):
    """One worker's gaps under `random`: `Gaps.next_ns`, one after another."""
    state = (seed + (worker + 1) * INCREMENT) & MASK
    mean_ns = workers * float(NS_PER_S) / rate
    while True:
        state = (state + INCREMENT) & MASK
        mixed = state
        mixed = ((mixed ^ (mixed >> 30)) * MULTIPLIER_FIRST) & MASK
        mixed = ((mixed ^ (mixed >> 27)) * MULTIPLIER_SECOND) & MASK
        mixed ^= mixed >> 31
        uniform = ((mixed >> (64 - FRACTION_BITS)) + 1) / float(1 << FRACTION_BITS)
        yield int(-math.log(uniform) * mean_ns)


def instants(pattern, rate, seconds, workers):
    """Each planned instant of the plan, in nanoseconds from the start, in order."""
    count = requests(pattern, rate, seconds)
    if pattern["name"] != "random":
        return [offset_ns(pattern, rate, seconds, index) for index in range(count)]
    planned = []
    for worker in range(workers):
        # Worker `w` takes requests w, w + workers, and so on; its first is one gap after the start.
        draws = gaps(pattern["seed"], worker, workers, rate)
        taken = (count - worker - 1) // workers + 1 if count > worker else 0
        at = 0
        for _ in range(taken):
            at += next(draws)
            planned.append(at)
    return sorted(planned)


def rows(planned, seconds):
    """The requests planned in each second, as the rows count them: a random instant past the
    last second counts in the last row."""
    counts = [0] * seconds
    for at in planned:
        counts[min(at // NS_PER_S, seconds - 1)] += 1
    return counts
