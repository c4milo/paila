//! Which side set what a run measured (docs/design.md §9, decision 13). The rule reads three
//! signals and is pure: the worker and the main thread measure, and this module judges.
const std = @import("std");
const assert = std.debug.assert;

pub const constants = @import("constants.zig");

pub const Limit = enum {
    /// The tool sent late by itself, or a worker had no idle time.
    tool,
    /// The window was full while the tool had idle time.
    server,
    /// Each request left within the lateness limit of its plan.
    none,

    pub fn text(limit: Limit) []const u8 {
        return @tagName(limit);
    }
};

pub const Signals = struct {
    /// The p99.9 of the send lateness of the requests that found a free stream at their planned
    /// instant. No wait for a stream is in it, so it is the worker's own lateness.
    lateness_not_queued_p99_9_ns: u64,
    /// The CPU time of the worker that ran the most, and the time of the plan.
    busiest_worker_cpu_ns: u64,
    plan_ns: u64,
    /// The requests that waited in the queue, were refused, or were unanswered.
    queued: u64,
    refused: u64,
    unanswered: u64,
};

/// Whether the requests that were not queued left late.
pub fn late(signals: *const Signals) bool {
    return signals.lateness_not_queued_p99_9_ns >= constants.tool_lateness_ns_max;
}

/// Whether the busiest worker ran for 0.9 of the plan's time or more. A worker with no idle time
/// reads responses late, so its streams free late.
pub fn busy(signals: *const Signals) bool {
    assert(signals.plan_ns > 0);
    const cpu = @as(u128, signals.busiest_worker_cpu_ns) * constants.per_mille;
    return cpu >= @as(u128, signals.plan_ns) * constants.worker_busy_per_mille_max;
}

/// Whether a request waited for a stream, in the queue or past it.
pub fn waited(signals: *const Signals) bool {
    return signals.queued > 0 or signals.refused > 0 or signals.unanswered > 0;
}

/// The table of design §9.
pub fn judge(signals: *const Signals) Limit {
    if (late(signals) or busy(signals)) return .tool;
    if (waited(signals)) return .server;
    return .none;
}

const testing = std.testing;

/// A run in which each request left 37 µs late at most, the busiest worker ran 0.39 of a plan
/// of one second, and no request waited.
const quiet_lateness_ns = 37_000;
const quiet_cpu_ns = 390_000_000;
const quiet_plan_ns = 1_000_000_000;
const quiet: Signals = .{
    .lateness_not_queued_p99_9_ns = quiet_lateness_ns,
    .busiest_worker_cpu_ns = quiet_cpu_ns,
    .plan_ns = quiet_plan_ns,
    .queued = 0,
    .refused = 0,
    .unanswered = 0,
};

test "design §9: no limit when each request left on time and none waited" {
    try testing.expectEqual(Limit.none, judge(&quiet));
}

test "design §9: the server was the limit when a request waited and the tool had idle time" {
    for ([_][]const u8{ "queued", "refused", "unanswered" }) |field| {
        var signals = quiet;
        inline for (.{ "queued", "refused", "unanswered" }) |name| {
            if (std.mem.eql(u8, name, field)) @field(signals, name) = 1;
        }
        try testing.expectEqual(Limit.server, judge(&signals));
    }
}

test "design §9: the tool was the limit when it sent late, whatever waited" {
    var signals = quiet;
    signals.lateness_not_queued_p99_9_ns = constants.tool_lateness_ns_max - 1;
    try testing.expectEqual(Limit.none, judge(&signals));
    signals.lateness_not_queued_p99_9_ns = constants.tool_lateness_ns_max;
    try testing.expectEqual(Limit.tool, judge(&signals));
    signals.queued = 5;
    try testing.expectEqual(Limit.tool, judge(&signals));
}

test "design §9: the tool was the limit when a worker ran 0.9 of the plan's time" {
    var signals = quiet;
    signals.queued = 5;
    signals.busiest_worker_cpu_ns = 899_999_999;
    try testing.expectEqual(Limit.server, judge(&signals));
    signals.busiest_worker_cpu_ns = 900_000_000;
    try testing.expectEqual(Limit.tool, judge(&signals));
    signals.queued = 0;
    try testing.expectEqual(Limit.tool, judge(&signals));
    // The share counts against the plan's own time, whatever it is.
    signals.plan_ns = 5_000_000_000;
    try testing.expectEqual(Limit.none, judge(&signals));
    signals.busiest_worker_cpu_ns = 4_500_000_000;
    try testing.expectEqual(Limit.tool, judge(&signals));
}

test "the JSON writes each limit by its name" {
    try testing.expectEqualStrings("tool", Limit.tool.text());
    try testing.expectEqualStrings("server", Limit.server.text());
    try testing.expectEqualStrings("none", Limit.none.text());
}
