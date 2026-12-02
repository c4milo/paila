//! The pattern of a plan's planned instants (docs/design.md §5, decision 25). Each pattern is a
//! pure function of the command line: no event of a run moves an instant.
//!
//! - `even`: request `i` is planned `i / rate` after the start.
//! - `bursts`: `count` requests are planned at one instant, each `period_ns`.
//! - `ramp`: the rate changes in a line from `rate` to `end_rate` over the plan's seconds.
//! - `random`: the gaps between a worker's requests are drawn from a seed, with a mean of
//!   `workers / rate`. The gaps are exponential, so the arrivals are a Poisson process, as the
//!   requests of many clients that do not know of each other are.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");

pub const Pattern = union(enum) {
    even,
    bursts: struct { period_ns: u64, count: u64 },
    ramp: struct { end_rate: u64, seconds: u64 },
    random: struct { seed: u64 },

    /// The name the output writes.
    pub fn name(pattern: Pattern) []const u8 {
        return @tagName(pattern);
    }

    /// The requests of a plan of `seconds` at `rate`, which is the first rate of a ramp.
    pub fn requests(pattern: Pattern, rate: u64, seconds: u64) u64 {
        return switch (pattern) {
            .even, .random => rate * seconds,
            // A burst at the start, and one each period that begins inside the plan.
            .bursts => |bursts| ((seconds * constants.ns_per_s - 1) / bursts.period_ns + 1) * bursts.count,
            // The area under the line from `rate` to `end_rate`.
            .ramp => |ramp| (rate + ramp.end_rate) * seconds / triangle_halves,
        };
    }

    /// The time from the start to the planned instant of request `index`, for each pattern but
    /// `random`, whose instants are drawn one after another.
    pub fn offset_ns(pattern: Pattern, rate: u64, index: u64) u64 {
        return switch (pattern) {
            // The product is taken in 128 bits, so no index of a plan overflows, and no error
            // adds up from one request to the next.
            .even => @intCast(@as(u128, index) * constants.ns_per_s / rate),
            .bursts => |bursts| (index / bursts.count) * bursts.period_ns,
            .ramp => |ramp| ramp_offset_ns(rate, ramp.end_rate, ramp.seconds, index),
            .random => unreachable,
        };
    }
};

/// The area under a line is its mean height times its width: the two ends' sum, halved.
const triangle_halves = 2;

/// The instant at which a rate that changes in a line from `first` to `last` over `seconds` has
/// planned `index` requests. The count of requests by time `t` is `first * t + (last - first) *
/// t^2 / (2 * seconds)`, and this is the `t` that gives `index`.
fn ramp_offset_ns(first: u64, last: u64, seconds: u64, index: u64) u64 {
    assert(seconds > 0 and (first > 0 or last > 0));
    const from: f64 = @floatFromInt(first);
    const to: f64 = @floatFromInt(last);
    const span: f64 = @floatFromInt(seconds);
    const planned: f64 = @floatFromInt(index);
    if (first == last) return @intFromFloat(planned / from * ns_per_s_float);
    const slope = (to - from) / span;
    // The root of the count's quadratic. Its square is `last^2` at the plan's last request, so
    // it is never under 0 inside a plan, and a rounding under 0 reads as 0.
    const root = @sqrt(@max(from * from + 2.0 * slope * planned, 0.0));
    const offset_s = @min(@max((root - from) / slope, 0.0), span);
    return @intFromFloat(offset_s * ns_per_s_float);
}
const ns_per_s_float: f64 = @floatFromInt(constants.ns_per_s);

/// The draws of one worker's gaps under `random`: SplitMix64, whose state is the seed and the
/// worker. A run with the same seed and the same count of workers plans the same instants.
pub const Gaps = struct {
    state: u64,
    /// The mean gap between two requests of one worker, in nanoseconds.
    mean_ns: f64,

    const increment: u64 = 0x9E3779B97F4A7C15;
    const multiplier_first: u64 = 0xBF58476D1CE4E5B9;
    const multiplier_second: u64 = 0x94D049BB133111EB;
    const shift_first: u6 = 30;
    const shift_second: u6 = 27;
    const shift_third: u6 = 31;
    /// The bits of a draw that make its fraction: a double holds 53.
    const fraction_bits: u6 = 53;

    pub fn init(seed: u64, worker: u32, workers: u32, rate: u64) Gaps {
        assert(rate > 0 and worker < workers);
        const each_worker: f64 = @floatFromInt(workers);
        return .{
            // Each worker draws its own gaps: the same seed gives each worker another state.
            .state = seed +% (@as(u64, worker) + 1) *% increment,
            .mean_ns = each_worker * ns_per_s_float / @as(f64, @floatFromInt(rate)),
        };
    }

    /// The next gap: `-ln(u) * mean`, with `u` drawn evenly from above 0 to 1.
    pub fn next_ns(gaps: *Gaps) u64 {
        gaps.state +%= increment;
        var mixed = gaps.state;
        mixed = (mixed ^ (mixed >> shift_first)) *% multiplier_first;
        mixed = (mixed ^ (mixed >> shift_second)) *% multiplier_second;
        mixed ^= mixed >> shift_third;
        const fraction: f64 = @floatFromInt((mixed >> (@bitSizeOf(u64) - @as(u32, fraction_bits))) + 1);
        const uniform = fraction / @as(f64, @floatFromInt(@as(u64, 1) << fraction_bits));
        assert(uniform > 0.0 and uniform <= 1.0);
        return @intFromFloat(-@log(uniform) * gaps.mean_ns);
    }
};

const testing = std.testing;

test "decision 25: bursts plan their requests at one instant, each period" {
    const bursts: Pattern = .{ .bursts = .{ .period_ns = 250_000_000, .count = 100 } };
    try testing.expectEqual(0, bursts.offset_ns(1, 0));
    try testing.expectEqual(0, bursts.offset_ns(1, 99));
    try testing.expectEqual(250_000_000, bursts.offset_ns(1, 100));
    try testing.expectEqual(750_000_000, bursts.offset_ns(1, 399));
    // Four bursts begin inside each second, the one at the start among them.
    try testing.expectEqual(400, bursts.requests(1, 1));
    try testing.expectEqual(1_200, bursts.requests(1, 3));
    // A period that does not divide a second: the bursts at 0 s, 0.4 s and 0.8 s.
    const odd: Pattern = .{ .bursts = .{ .period_ns = 400_000_000, .count = 7 } };
    try testing.expectEqual(21, odd.requests(1, 1));
    try testing.expectEqualStrings("bursts", bursts.name());
}

test "decision 25: a ramp plans the area under its line, and each request where the line has counted it" {
    const up: Pattern = .{ .ramp = .{ .end_rate = 900, .seconds = 4 } };
    try testing.expectEqual(2_000, up.requests(100, 4));
    try testing.expectEqual(0, up.offset_ns(100, 0));
    // The counts at each second's end are 200, 600, 1,200 and 2,000.
    for ([_][2]u64{ .{ 200, 1 }, .{ 600, 2 }, .{ 1_200, 3 }, .{ 2_000, 4 } }) |pair| {
        const offset = up.offset_ns(100, pair[0]);
        const expected = pair[1] * constants.ns_per_s;
        try testing.expect(offset + 1_000 >= expected and offset <= expected + 1_000);
    }
    // No request is planned before the one before it, up a ramp or down one.
    const down: Pattern = .{ .ramp = .{ .end_rate = 100, .seconds = 4 } };
    for ([_]struct { Pattern, u64 }{ .{ up, 100 }, .{ down, 900 } }) |entry| {
        var before: u64 = 0;
        for (0..entry[0].requests(entry[1], 4)) |index| {
            const offset = entry[0].offset_ns(entry[1], index);
            try testing.expect(offset >= before and offset <= 4 * constants.ns_per_s);
            before = offset;
        }
    }
    // A ramp from a rate to the same rate is the even plan.
    const flat: Pattern = .{ .ramp = .{ .end_rate = 500, .seconds = 2 } };
    try testing.expectEqual(1_000, flat.requests(500, 2));
    try testing.expectEqual(constants.ns_per_s, flat.offset_ns(500, 500));
}

test "decision 25: the gaps of one seed are the same in each run, and their mean is the plan's" {
    var first = Gaps.init(7, 0, 2, 2_000);
    var again = Gaps.init(7, 0, 2, 2_000);
    var other_worker = Gaps.init(7, 1, 2, 2_000);
    var other_seed = Gaps.init(8, 0, 2, 2_000);
    var sum_ns: u64 = 0;
    var same_as_other_worker: u32 = 0;
    var same_as_other_seed: u32 = 0;
    const draws = 100_000;
    for (0..draws) |_| {
        const gap = first.next_ns();
        try testing.expectEqual(gap, again.next_ns());
        same_as_other_worker += @intFromBool(gap == other_worker.next_ns());
        same_as_other_seed += @intFromBool(gap == other_seed.next_ns());
        sum_ns += gap;
    }
    // Two workers at 2,000 req/s: each worker's mean gap is 1 ms, within 2% over 100,000 draws.
    const mean_ns = sum_ns / draws;
    try testing.expect(mean_ns > 980_000 and mean_ns < 1_020_000);
    try testing.expect(same_as_other_worker < 10 and same_as_other_seed < 10);
}

test "decision 25: an even plan and a random one hold the rate times the seconds" {
    const even: Pattern = .even;
    try testing.expectEqual(120_000, even.requests(40_000, 3));
    try testing.expectEqual(25_000, even.offset_ns(40_000, 1));
    const random: Pattern = .{ .random = .{ .seed = 1 } };
    try testing.expectEqual(120_000, random.requests(40_000, 3));
}
