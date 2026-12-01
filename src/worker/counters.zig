//! What a worker publishes for `--progress` (docs/design.md §11.3, decision 17): a few counts that
//! only rise, on cache lines of the worker's own. The worker stores them once a cycle, whether or
//! not the option is given, and the main thread loads them once a second. Nothing resets a
//! count, and the main thread writes nothing that a worker reads.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");

const Count = std.atomic.Value(u64);

pub const Counters = struct {
    planned: Count align(std.atomic.cache_line) = .init(0),
    sent: Count = .init(0),
    answered: Count = .init(0),
    /// The sum of the send lateness of each request sent, in nanoseconds.
    lateness_sum_ns: Count = .init(0),
    /// The requests sent whose lateness was under each decade's bound, and past the last.
    lateness_decades: [constants.lateness_decades]Count = @splat(.init(0)),

    /// What the worker holds between two stores: plain counts of its own.
    pub const Local = struct {
        planned: u64 = 0,
        sent: u64 = 0,
        answered: u64 = 0,
        lateness_sum_ns: u64 = 0,
        lateness_decades: [constants.lateness_decades]u64 = @splat(0),

        /// Counts one request sent `lateness_ns` after its planned instant.
        pub fn count_sent(local: *Local, lateness_ns: u64) void {
            local.sent += 1;
            local.lateness_sum_ns +|= lateness_ns;
            local.lateness_decades[decade_of(lateness_ns)] += 1;
        }
    };

    /// Stores the worker's counts, once a cycle.
    pub fn publish(counters: *Counters, local: *const Local) void {
        counters.planned.store(local.planned, .monotonic);
        counters.sent.store(local.sent, .monotonic);
        counters.answered.store(local.answered, .monotonic);
        counters.lateness_sum_ns.store(local.lateness_sum_ns, .monotonic);
        for (&counters.lateness_decades, local.lateness_decades) |*decade, count| decade.store(count, .monotonic);
    }

    /// Loads the counts, on the main thread.
    pub fn load(counters: *const Counters) Local {
        var local: Local = .{
            .planned = counters.planned.load(.monotonic),
            .sent = counters.sent.load(.monotonic),
            .answered = counters.answered.load(.monotonic),
            .lateness_sum_ns = counters.lateness_sum_ns.load(.monotonic),
        };
        for (&local.lateness_decades, &counters.lateness_decades) |*count, *decade| count.* = decade.load(.monotonic);
        return local;
    }
};

/// The decade that holds `lateness_ns`: 0 for under 1 µs, and the last for 1 s or more.
pub fn decade_of(lateness_ns: u64) u32 {
    var bound_ns = constants.lateness_decade_first_ns;
    for (0..constants.lateness_decades - 1) |decade| {
        if (lateness_ns < bound_ns) return @intCast(decade);
        bound_ns *= constants.lateness_decade_factor;
    }
    return constants.lateness_decades - 1;
}

/// The upper bound of `decade` in nanoseconds, or null for the last, which has none.
pub fn decade_bound_ns(decade: u32) ?u64 {
    assert(decade < constants.lateness_decades);
    if (decade == constants.lateness_decades - 1) return null;
    var bound_ns = constants.lateness_decade_first_ns;
    for (0..decade) |_| bound_ns *= constants.lateness_decade_factor;
    return bound_ns;
}

/// The bound under which 99.9% of `sent` requests left, from the counts of each decade over
/// one second. Null when the second sent none, or when the bound is past the last decade.
pub fn bound_of_most(decades: *const [constants.lateness_decades]u64) ?u64 {
    var sent: u64 = 0;
    for (decades) |count| sent += count;
    if (sent == 0) return null;
    // 99.9% of the requests, rounded up: all but one in a thousand.
    const target = sent - sent / most_divisor;
    var running: u64 = 0;
    for (decades, 0..) |count, decade| {
        running += count;
        if (running >= target) return decade_bound_ns(@intCast(decade));
    }
    unreachable;
}

/// One request in this many may leave past the bound that `bound_of_most` gives.
const most_divisor = 1_000;

const testing = std.testing;

test "design §11.3: a lateness counts in its decade" {
    try testing.expectEqual(0, decade_of(0));
    try testing.expectEqual(0, decade_of(999));
    try testing.expectEqual(1, decade_of(1_000));
    try testing.expectEqual(2, decade_of(99_999));
    try testing.expectEqual(3, decade_of(100_000));
    try testing.expectEqual(6, decade_of(999_999_999));
    try testing.expectEqual(7, decade_of(1_000_000_000));
    try testing.expectEqual(7, decade_of(std.math.maxInt(u64)));
    try testing.expectEqual(1_000, decade_bound_ns(0).?);
    try testing.expectEqual(100_000, decade_bound_ns(2).?);
    try testing.expectEqual(1_000_000_000, decade_bound_ns(6).?);
    try testing.expectEqual(null, decade_bound_ns(7));
}

test "design §11.3: the bound under which 99.9% of a second's requests left" {
    var decades: [constants.lateness_decades]u64 = @splat(0);
    try testing.expectEqual(null, bound_of_most(&decades));
    decades[1] = 9_990;
    decades[4] = 10;
    // Ten in 10,000 are late: exactly one in a thousand, which the bound leaves out.
    try testing.expectEqual(10_000, bound_of_most(&decades).?);
    decades[4] = 11;
    try testing.expectEqual(10_000_000, bound_of_most(&decades).?);
    decades[7] = 1_000;
    try testing.expectEqual(null, bound_of_most(&decades));
}

test "decision 17: the main thread loads what the worker stored" {
    var counters: Counters = .{};
    var local: Counters.Local = .{};
    local.planned = 5;
    local.answered = 3;
    local.count_sent(4_000);
    local.count_sent(250_000);
    counters.publish(&local);
    const loaded = counters.load();
    try testing.expectEqual(5, loaded.planned);
    try testing.expectEqual(2, loaded.sent);
    try testing.expectEqual(3, loaded.answered);
    try testing.expectEqual(254_000, loaded.lateness_sum_ns);
    try testing.expectEqual(1, loaded.lateness_decades[1]);
    try testing.expectEqual(1, loaded.lateness_decades[3]);
}
