//! Which side set what a run measured (docs/design.md §9, decision 13). The rule reads three
//! signals and is pure: the worker and the main thread measure, and this module judges.
const std = @import("std");
const assert = std.debug.assert;

pub const constants = @import("constants.zig");

pub const Limit = enum {
    /// The tool sent a tenth of its requests late by itself, or more.
    tool,
    /// Requests waited for a stream or a connection while the tool sent on time.
    server,
    /// Each request found a free stream, and the tool sent on time.
    none,

    pub fn text(limit: Limit) []const u8 {
        return @tagName(limit);
    }
};

pub const Signals = struct {
    /// The requests that found a free stream at their planned instant on a connection that was
    /// open, and those of them that left `tool_lateness_ns_max` late or more. No wait for a
    /// stream or a connection is in that lateness, so it is the worker's own.
    sent_not_queued: u64,
    late_not_queued: u64,
    /// The p99.9 of that lateness, which the output writes beside the verdict.
    lateness_not_queued_p99_9_ns: u64,
    /// The requests of the plan, and those of them that found no free stream at their planned
    /// instant: they waited in the queue, or the full queue refused them. A request that waited
    /// and then had no response by the drain's end counts once, as queued.
    planned: u64,
    queued: u64,
    refused: u64,
    /// The requests that found a free stream on a closed connection: after a timeout or the
    /// server's close, the client had to connect again. Each left once it connected, or ended
    /// unsent when no connect passed. They waited for the server.
    waited_for_connection: u64,

    /// The requests that found no free stream, or no open connection, at their planned instant.
    /// The pacer gives each request a stream, a place in the queue, or a refusal, and a request
    /// that waited for a connection had a stream, so the sum is at most `planned`.
    pub fn waiting(signals: *const Signals) u64 {
        return signals.queued + signals.refused + signals.waited_for_connection;
    }
};

/// The share of the requests that were not queued which left late, in parts of a thousand,
/// rounded down. 0 when no request was sent so.
pub fn late_per_mille(signals: *const Signals) u64 {
    assert(signals.late_not_queued <= signals.sent_not_queued);
    if (signals.sent_not_queued == 0) return 0;
    return @intCast(@as(u128, signals.late_not_queued) * constants.per_mille / signals.sent_not_queued);
}

/// Whether the tool sent a tenth of its requests late, or more.
pub fn late(signals: *const Signals) bool {
    assert(signals.late_not_queued <= signals.sent_not_queued);
    // An exact comparison: the share is at or past the limit, with no rounding.
    const scaled = @as(u128, signals.late_not_queued) * constants.per_mille;
    return signals.sent_not_queued > 0 and scaled >= @as(u128, signals.sent_not_queued) * constants.tool_late_per_mille_max;
}

/// Whether the tool's own lateness passes `tool_lateness_ns_max` at p99.9 while the tool was not
/// the limit: the latency past p99 then holds the tool's lateness.
pub fn late_tail(signals: *const Signals) bool {
    return !late(signals) and signals.lateness_not_queued_p99_9_ns >= constants.tool_lateness_ns_max;
}

/// The share of the planned requests that waited for a stream or a connection, in parts of a
/// thousand, rounded down. 0 with no request planned.
pub fn waited_per_mille(signals: *const Signals) u64 {
    assert(signals.waiting() <= signals.planned);
    if (signals.planned == 0) return 0;
    return @intCast(@as(u128, signals.waiting()) * constants.per_mille / signals.planned);
}

/// Whether a tenth of the planned requests waited for a stream or a connection, or more.
pub fn waited(signals: *const Signals) bool {
    assert(signals.waiting() <= signals.planned);
    const scaled = @as(u128, signals.waiting()) * constants.per_mille;
    return signals.planned > 0 and scaled >= @as(u128, signals.planned) * constants.server_waited_per_mille_max;
}

/// The table of design §9.
pub fn judge(signals: *const Signals) Limit {
    if (late(signals)) return .tool;
    if (waited(signals)) return .server;
    return .none;
}

const testing = std.testing;

/// A run of 1,000,000 requests in which none waited, 37 left late, and the p99.9 of the tool's
/// lateness is 61 µs.
const quiet_sent = 1_000_000;
const quiet_late = 37;
const quiet_p99_9_ns = 61_000;
const quiet: Signals = .{
    .sent_not_queued = quiet_sent,
    .late_not_queued = quiet_late,
    .lateness_not_queued_p99_9_ns = quiet_p99_9_ns,
    .planned = quiet_sent,
    .queued = 0,
    .refused = 0,
    .waited_for_connection = 0,
};

test "design §9: no limit when the tool sent on time and no request waited" {
    try testing.expectEqual(Limit.none, judge(&quiet));
    try testing.expect(!late_tail(&quiet));
    try testing.expectEqual(0, late_per_mille(&quiet));
}

test "decision 21: the server was the limit when a tenth of the requests waited and the tool sent on time" {
    for ([_][]const u8{ "queued", "refused", "waited_for_connection" }) |field| {
        var signals = quiet;
        inline for (.{ "queued", "refused", "waited_for_connection" }) |name| {
            if (std.mem.eql(u8, name, field)) @field(signals, name) = quiet_sent / 10 - 1;
        }
        // One request under a tenth is no limit, and the kinds of wait add up.
        try testing.expectEqual(Limit.none, judge(&signals));
        try testing.expectEqual(99, waited_per_mille(&signals));
        signals.queued += 1;
        try testing.expectEqual(Limit.server, judge(&signals));
        try testing.expectEqual(100, waited_per_mille(&signals));
    }
    var none = quiet;
    none.planned = 0;
    try testing.expectEqual(0, waited_per_mille(&none));
    // Each request of an overload waited, and the drain's end left some of them unanswered: the
    // share is whole, and no request counts twice.
    var each: Signals = quiet;
    each.queued = quiet_sent / 4;
    each.refused = quiet_sent - each.queued;
    try testing.expectEqual(1_000, waited_per_mille(&each));
    try testing.expectEqual(Limit.server, judge(&each));
}

test "decision 21: the tool was the limit when a tenth of its sends left late, whatever waited" {
    var signals = quiet;
    signals.late_not_queued = quiet_sent / 10 - 1;
    try testing.expectEqual(Limit.none, judge(&signals));
    try testing.expectEqual(99, late_per_mille(&signals));
    signals.late_not_queued = quiet_sent / 10;
    try testing.expectEqual(Limit.tool, judge(&signals));
    try testing.expectEqual(100, late_per_mille(&signals));
    signals.queued = quiet_sent;
    try testing.expectEqual(Limit.tool, judge(&signals));
    // A run whose requests each waited has no send of the tool's own to judge.
    signals.sent_not_queued = 0;
    signals.late_not_queued = 0;
    try testing.expectEqual(Limit.server, judge(&signals));
    try testing.expectEqual(0, late_per_mille(&signals));
}

test "decision 21: a late tail is not the limit, and the output names it" {
    var signals = quiet;
    // One send in a thousand left late: the p99.9 passes the limit, and the share does not.
    signals.late_not_queued = quiet_sent / 1_000;
    signals.lateness_not_queued_p99_9_ns = constants.tool_lateness_ns_max;
    try testing.expectEqual(Limit.none, judge(&signals));
    try testing.expect(late_tail(&signals));
    signals.lateness_not_queued_p99_9_ns = constants.tool_lateness_ns_max - 1;
    try testing.expect(!late_tail(&signals));
    // Where the tool was the limit, the verdict says so, and no tail line repeats it.
    signals.late_not_queued = quiet_sent / 2;
    signals.lateness_not_queued_p99_9_ns = constants.tool_lateness_ns_max;
    try testing.expectEqual(Limit.tool, judge(&signals));
    try testing.expect(!late_tail(&signals));
}

test "the JSON writes each limit by its name" {
    try testing.expectEqualStrings("tool", Limit.tool.text());
    try testing.expectEqualStrings("server", Limit.server.text());
    try testing.expectEqualStrings("none", Limit.none.text());
}
