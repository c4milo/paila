//! What one worker counted in a run (docs/design.md §8 and §11): its histograms, each status and
//! each cause, and how its planned requests ended. The main thread adds the workers' tallies at
//! the end.
const std = @import("std");
const assert = std.debug.assert;
const histogram = @import("histogram");
const plan = @import("plan");
const constants = @import("constants.zig");
const ErrorKind = @import("error_kind.zig").ErrorKind;

const Histogram = histogram.Histogram;

pub const Tally = struct {
    /// The response's end minus the planned instant, for each answered request.
    latency: Histogram,
    /// The response's end minus the send instant, for each answered request: what a tool that
    /// times from the send would report (check 2).
    from_send: Histogram,
    /// The send instant minus the planned instant, for each request sent, and for those of them
    /// that found a free stream at their planned instant.
    send_lateness: Histogram,
    send_lateness_not_queued: Histogram,
    /// The instant a request left the queue minus its planned instant.
    queue_wait: Histogram,
    statuses: [constants.status_codes]u64,
    errors: [ErrorKind.count]u64,
    counts: plan.Counts,
    /// The requests handed to the kernel.
    sent: u64,
    /// The instant the last response ended, or 0 with none.
    last_end_ns: u64,
    /// The preamble: its requests, those with no response, and its time.
    preamble_requests: u32,
    preamble_failed: u32,
    preamble_ns: u64,
    /// The worker's CPU time from the start of the plan to the end of the drain.
    cpu_ns: u64,

    pub fn init(tally: *Tally) void {
        tally.latency.init();
        tally.from_send.init();
        tally.send_lateness.init();
        tally.send_lateness_not_queued.init();
        tally.queue_wait.init();
        tally.statuses = @splat(0);
        tally.errors = @splat(0);
        tally.counts = .{};
        tally.sent = 0;
        tally.last_end_ns = 0;
        tally.preamble_requests = 0;
        tally.preamble_failed = 0;
        tally.preamble_ns = 0;
        tally.cpu_ns = 0;
    }

    /// Adds another worker's tally. The preamble's time and the last response are the greatest
    /// of both, since the workers run at once.
    pub fn merge(tally: *Tally, other: *const Tally) void {
        assert(tally != other);
        tally.latency.merge(&other.latency);
        tally.from_send.merge(&other.from_send);
        tally.send_lateness.merge(&other.send_lateness);
        tally.send_lateness_not_queued.merge(&other.send_lateness_not_queued);
        tally.queue_wait.merge(&other.queue_wait);
        for (&tally.statuses, &other.statuses) |*count, added| count.* += added;
        for (&tally.errors, &other.errors) |*count, added| count.* += added;
        inline for (@typeInfo(plan.Counts).@"struct".fields) |field| {
            @field(tally.counts, field.name) += @field(other.counts, field.name);
        }
        tally.sent += other.sent;
        tally.last_end_ns = @max(tally.last_end_ns, other.last_end_ns);
        tally.preamble_requests += other.preamble_requests;
        tally.preamble_failed += other.preamble_failed;
        tally.preamble_ns = @max(tally.preamble_ns, other.preamble_ns);
        tally.cpu_ns += other.cpu_ns;
    }

    pub fn count_error(tally: *Tally, kind: ErrorKind) void {
        tally.errors[@intFromEnum(kind)] += 1;
    }

    pub fn count_status(tally: *Tally, status: u32) void {
        tally.statuses[@min(status, constants.status_codes - 1)] += 1;
    }

    /// INV-1 (docs/design.md §2): each planned request ended in one way, and the causes the
    /// output names add up to the requests that failed, were refused or were unanswered.
    pub fn holds_invariant(tally: *const Tally) bool {
        const counts = &tally.counts;
        if (counts.planned != counts.answered + counts.failed + counts.refused + counts.unanswered) return false;
        var answered: u64 = 0;
        for (tally.statuses) |count| answered += count;
        if (answered != counts.answered or tally.latency.count != counts.answered) return false;
        var named: u64 = 0;
        for (tally.errors) |count| named += count;
        const preamble_errors = tally.errors[@intFromEnum(ErrorKind.preamble_failed)];
        return named - preamble_errors == counts.failed + counts.refused + counts.unanswered;
    }
};

const testing = std.testing;

/// The two tallies of the tests below, outside any stack frame: each holds five histograms.
threadlocal var first: Tally align(@alignOf(Tally)) = undefined;
threadlocal var second: Tally align(@alignOf(Tally)) = undefined;

test "design §8: the merge adds each count, and keeps the latest end and the longest preamble" {
    first.init();
    second.init();
    first.latency.record(100_000);
    first.count_status(200);
    first.counts = .{ .planned = 3, .answered = 1, .failed = 1, .refused = 1, .unanswered = 0, .queued = 2 };
    first.count_error(.closed);
    first.count_error(.queue_full);
    first.sent = 2;
    first.last_end_ns = 400;
    first.preamble_requests = 4;
    first.preamble_ns = 9_000;
    first.cpu_ns = 10;
    second.latency.record(300_000);
    second.count_status(700);
    second.counts = .{ .planned = 2, .answered = 1, .failed = 0, .refused = 0, .unanswered = 1, .queued = 0 };
    second.count_error(.no_response);
    second.count_error(.preamble_failed);
    second.sent = 2;
    second.last_end_ns = 500;
    second.preamble_requests = 4;
    second.preamble_failed = 1;
    second.preamble_ns = 12_000;
    second.cpu_ns = 5;
    try testing.expect(first.holds_invariant() and second.holds_invariant());
    first.merge(&second);
    try testing.expectEqual(5, first.counts.planned);
    try testing.expectEqual(2, first.counts.answered);
    try testing.expectEqual(2, first.latency.count);
    try testing.expectEqual(1, first.statuses[200]);
    // A status past the table counts in its last entry.
    try testing.expectEqual(1, first.statuses[constants.status_codes - 1]);
    try testing.expectEqual(1, first.errors[@intFromEnum(ErrorKind.no_response)]);
    try testing.expectEqual(4, first.sent);
    try testing.expectEqual(500, first.last_end_ns);
    try testing.expectEqual(8, first.preamble_requests);
    try testing.expectEqual(1, first.preamble_failed);
    try testing.expectEqual(12_000, first.preamble_ns);
    try testing.expectEqual(15, first.cpu_ns);
    try testing.expect(first.holds_invariant());
}

test "INV-1: a request that ended in no way, or in a way the output does not name, breaks it" {
    first.init();
    first.counts = .{ .planned = 2, .answered = 1, .failed = 1, .refused = 0, .unanswered = 0, .queued = 0 };
    first.latency.record(1);
    first.count_status(200);
    first.count_error(.reset);
    try testing.expect(first.holds_invariant());
    first.counts.planned = 3;
    try testing.expect(!first.holds_invariant());
    first.counts.planned = 2;
    first.errors[@intFromEnum(ErrorKind.reset)] = 0;
    try testing.expect(!first.holds_invariant());
    first.count_error(.reset);
    first.count_status(200);
    try testing.expect(!first.holds_invariant());
}
