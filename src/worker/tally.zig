//! What one worker counted in one step of a run (docs/design.md §8 and §11): its histograms, each
//! status and each cause, and how its planned requests ended. A run of one rate has one step, and a
//! ladder one step a rate (decision 34). The main thread adds the workers' tallies at each step's
//! end.
const std = @import("std");
const assert = std.debug.assert;
const histogram = @import("histogram");
const plan = @import("plan");
const constants = @import("constants.zig");
const ErrorKind = @import("error_kind.zig").ErrorKind;

const Histogram = histogram.Histogram;

/// What the requests planned in one second of the plan did (decision 23): how each ended, and
/// the latency and the send lateness of those that were answered or sent. A warm-up second has
/// a row too.
pub const Row = struct {
    planned: u64 = 0,
    answered: u64 = 0,
    failed: u64 = 0,
    refused: u64 = 0,
    unanswered: u64 = 0,
    queued: u64 = 0,
    latency_sum_ns: u64 = 0,
    latency_max_ns: u64 = 0,
    lateness_max_ns: u64 = 0,

    pub fn merge(row: *Row, other: *const Row) void {
        inline for (.{ "planned", "answered", "failed", "refused", "unanswered", "queued" }) |name| {
            @field(row, name) += @field(other, name);
        }
        row.latency_sum_ns +|= other.latency_sum_ns;
        row.latency_max_ns = @max(row.latency_max_ns, other.latency_max_ns);
        row.lateness_max_ns = @max(row.lateness_max_ns, other.lateness_max_ns);
    }

    /// The row's counts, as the plan's counts.
    pub fn counts(row: *const Row) plan.Counts {
        return .{ .planned = row.planned, .answered = row.answered, .failed = row.failed, .refused = row.refused, .unanswered = row.unanswered, .queued = row.queued };
    }
};

/// How a request ended, for `Tally.count_end`.
pub const End = enum { answered, failed, refused, unanswered };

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
    /// Under `--grpc`, the answered requests of each gRPC status, and those whose response
    /// carried no status that is a code (decision 31).
    grpc_statuses: [constants.grpc_codes]u64,
    grpc_missing: u64,
    errors: [ErrorKind.count]u64,
    /// The requests of the measured seconds, and of the warm-up before them, which no histogram
    /// and no other count of the tally holds (decision 23).
    counts: plan.Counts,
    warmup: plan.Counts,
    /// One row for each second of the plan, the warm-up's first, in memory of the caller's.
    rows: []Row,
    /// The plan's start, and the instant its measured seconds start at: both 0 until `begin`.
    start_ns: u64,
    measure_from_ns: u64,
    /// The requests handed to the kernel.
    sent: u64,
    /// The requests that found a free stream on a closed connection, and left once the client
    /// connected again or ended unsent (decision 21).
    waited_for_connection: u64,
    /// The instant the last response ended, or 0 with none.
    last_end_ns: u64,
    /// The time from the plan's last instant to the drain's end (decision 10).
    drain_ns: u64,
    /// The preamble: its requests, those with no response, their causes (decision 27), and its
    /// time. The preamble runs once, before the first step, and each step's tally keeps it.
    preamble_requests: u32,
    preamble_failed: u32,
    preamble_errors: [ErrorKind.count]u64,
    preamble_ns: u64,
    /// The worker's CPU time from the start of the plan to the end of the drain.
    cpu_ns: u64,

    pub fn init(tally: *Tally, rows: []Row) void {
        assert(rows.len > 0);
        @memset(rows, .{});
        tally.rows = rows;
        tally.warmup = .{};
        tally.start_ns = 0;
        tally.measure_from_ns = 0;
        tally.latency.init();
        tally.from_send.init();
        tally.send_lateness.init();
        tally.send_lateness_not_queued.init();
        tally.queue_wait.init();
        tally.statuses = @splat(0);
        tally.grpc_statuses = @splat(0);
        tally.grpc_missing = 0;
        tally.errors = @splat(0);
        tally.counts = .{};
        tally.sent = 0;
        tally.waited_for_connection = 0;
        tally.last_end_ns = 0;
        tally.drain_ns = 0;
        tally.preamble_requests = 0;
        tally.preamble_failed = 0;
        tally.preamble_errors = @splat(0);
        tally.preamble_ns = 0;
        tally.cpu_ns = 0;
    }

    /// Clears what one step counted in `rows`, for the next step of a ladder (decision 34). The
    /// preamble's counts stay, and so does the cause that names each failed preamble.
    pub fn restart(tally: *Tally, rows: []Row) void {
        const requests = tally.preamble_requests;
        const failed = tally.preamble_failed;
        const errors = tally.preamble_errors;
        const preamble_ns = tally.preamble_ns;
        tally.init(rows);
        tally.preamble_requests = requests;
        tally.preamble_failed = failed;
        tally.preamble_errors = errors;
        tally.preamble_ns = preamble_ns;
        tally.errors[@intFromEnum(ErrorKind.preamble_failed)] = failed;
    }

    /// Sets the plan's start, and its warm-up, whose requests count in their rows alone.
    pub fn begin(tally: *Tally, start_ns: u64, warmup_ns: u64) void {
        assert(start_ns > 0 and warmup_ns / constants.ns_per_s < tally.rows.len);
        tally.start_ns = start_ns;
        tally.measure_from_ns = start_ns + warmup_ns;
    }

    /// Whether a request planned at `planned_ns` counts in the histograms: it is past the warm-up.
    pub fn measured(tally: *const Tally, planned_ns: u64) bool {
        return planned_ns >= tally.measure_from_ns;
    }

    /// The row of the second that `planned_ns` is in.
    pub fn row(tally: *Tally, planned_ns: u64) *Row {
        assert(tally.start_ns > 0 and planned_ns >= tally.start_ns);
        // A plan of random instants may plan its last requests past its last second (decision
        // 25): they count in the last row.
        const index = @min((planned_ns - tally.start_ns) / constants.ns_per_s, tally.rows.len - 1);
        return &tally.rows[index];
    }

    /// Counts the end of the request planned at `planned_ns` in its row.
    pub fn count_end(tally: *Tally, planned_ns: u64, end: End) void {
        const counted = tally.row(planned_ns);
        switch (end) {
            .answered => counted.answered += 1,
            .failed => counted.failed += 1,
            .refused => counted.refused += 1,
            .unanswered => counted.unanswered += 1,
        }
    }

    /// Counts an error of a request planned at `planned_ns`, unless it is a warm-up request.
    pub fn count_error_at(tally: *Tally, planned_ns: u64, kind: ErrorKind) void {
        if (tally.measured(planned_ns)) tally.count_error(kind);
    }

    /// Sums the rows into `counts` and `warmup`, once the plan and its drain have ended.
    pub fn close(tally: *Tally) void {
        const warmup_seconds = (tally.measure_from_ns - tally.start_ns) / constants.ns_per_s;
        tally.counts = .{};
        tally.warmup = .{};
        for (tally.rows, 0..) |*counted, index| {
            const sum = if (index < warmup_seconds) &tally.warmup else &tally.counts;
            inline for (@typeInfo(plan.Counts).@"struct".fields) |field| {
                @field(sum, field.name) += @field(counted.counts(), field.name);
            }
        }
    }

    /// Adds another worker's tally of the same step. The preamble's time, the last response and
    /// the drain's time are the greatest of both, since the workers run at once.
    pub fn merge(tally: *Tally, other: *const Tally) void {
        assert(tally != other and tally.rows.len == other.rows.len);
        for (tally.rows, other.rows) |*counted, *added| counted.merge(added);
        inline for (@typeInfo(plan.Counts).@"struct".fields) |field| {
            @field(tally.warmup, field.name) += @field(other.warmup, field.name);
        }
        tally.start_ns = @max(tally.start_ns, other.start_ns);
        tally.measure_from_ns = @max(tally.measure_from_ns, other.measure_from_ns);
        tally.latency.merge(&other.latency);
        tally.from_send.merge(&other.from_send);
        tally.send_lateness.merge(&other.send_lateness);
        tally.send_lateness_not_queued.merge(&other.send_lateness_not_queued);
        tally.queue_wait.merge(&other.queue_wait);
        for (&tally.statuses, &other.statuses) |*count, added| count.* += added;
        for (&tally.grpc_statuses, &other.grpc_statuses) |*count, added| count.* += added;
        tally.grpc_missing += other.grpc_missing;
        for (&tally.errors, &other.errors) |*count, added| count.* += added;
        inline for (@typeInfo(plan.Counts).@"struct".fields) |field| {
            @field(tally.counts, field.name) += @field(other.counts, field.name);
        }
        tally.sent += other.sent;
        tally.waited_for_connection += other.waited_for_connection;
        tally.last_end_ns = @max(tally.last_end_ns, other.last_end_ns);
        tally.drain_ns = @max(tally.drain_ns, other.drain_ns);
        tally.preamble_requests += other.preamble_requests;
        tally.preamble_failed += other.preamble_failed;
        for (&tally.preamble_errors, &other.preamble_errors) |*count, added| count.* += added;
        tally.preamble_ns = @max(tally.preamble_ns, other.preamble_ns);
        tally.cpu_ns += other.cpu_ns;
    }

    pub fn count_error(tally: *Tally, kind: ErrorKind) void {
        tally.errors[@intFromEnum(kind)] += 1;
    }

    pub fn count_status(tally: *Tally, status: u32) void {
        tally.statuses[@min(status, constants.status_codes - 1)] += 1;
    }

    /// Counts the gRPC status of an answered request: its code, or null for none.
    pub fn count_grpc(tally: *Tally, code: ?u8) void {
        const known = code orelse {
            tally.grpc_missing += 1;
            return;
        };
        assert(known < constants.grpc_codes);
        tally.grpc_statuses[known] += 1;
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
/// The rows of each: a warm-up of one second, and two measured seconds.
const test_seconds = 3;
threadlocal var first_rows: [test_seconds]Row align(@alignOf(Row)) = undefined;
threadlocal var second_rows: [test_seconds]Row align(@alignOf(Row)) = undefined;

test "design §8: the merge adds each count, and keeps the latest end and the longest preamble" {
    first.init(&first_rows);
    second.init(&second_rows);
    first.latency.record(100_000);
    first.count_status(200);
    first.counts = .{ .planned = 3, .answered = 1, .failed = 1, .refused = 1, .unanswered = 0, .queued = 2 };
    first.count_error(.closed);
    first.count_error(.queue_full);
    first.sent = 2;
    first.waited_for_connection = 1;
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
    second.waited_for_connection = 1;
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
    try testing.expectEqual(2, first.waited_for_connection);
    try testing.expectEqual(500, first.last_end_ns);
    try testing.expectEqual(8, first.preamble_requests);
    try testing.expectEqual(1, first.preamble_failed);
    try testing.expectEqual(12_000, first.preamble_ns);
    try testing.expectEqual(15, first.cpu_ns);
    try testing.expect(first.holds_invariant());
}

test "decision 31: each gRPC status counts in its code, a missing one apart, and the merge adds both" {
    first.init(&first_rows);
    second.init(&second_rows);
    first.count_grpc(0);
    first.count_grpc(0);
    first.count_grpc(16);
    first.count_grpc(null);
    second.count_grpc(3);
    second.count_grpc(null);
    first.merge(&second);
    try testing.expectEqual(2, first.grpc_statuses[0]);
    try testing.expectEqual(1, first.grpc_statuses[3]);
    try testing.expectEqual(1, first.grpc_statuses[constants.grpc_codes - 1]);
    try testing.expectEqual(2, first.grpc_missing);
    var total: u64 = 0;
    for (first.grpc_statuses) |count| total += count;
    try testing.expectEqual(4, total);
}

test "INV-1: a request that ended in no way, or in a way the output does not name, breaks it" {
    first.init(&first_rows);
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

test "decision 23: a request counts in the row of its planned second, and a warm-up one in no histogram" {
    const start_ns = 5_000;
    first.init(&first_rows);
    first.begin(start_ns, constants.ns_per_s);
    // The last instant of the warm-up, and the first of the measured seconds.
    const warm_ns = start_ns + constants.ns_per_s - 1;
    const measured_ns = start_ns + constants.ns_per_s;
    try testing.expect(!first.measured(warm_ns) and first.measured(measured_ns));
    try testing.expectEqual(&first_rows[0], first.row(start_ns));
    try testing.expectEqual(&first_rows[0], first.row(warm_ns));
    try testing.expectEqual(&first_rows[1], first.row(measured_ns));
    try testing.expectEqual(&first_rows[2], first.row(start_ns + 3 * constants.ns_per_s - 1));
    // An instant past the plan's last second counts in the last row (decision 25).
    try testing.expectEqual(&first_rows[2], first.row(start_ns + 9 * constants.ns_per_s));
    for ([_]u64{ warm_ns, measured_ns }) |planned_ns| {
        first.row(planned_ns).planned += 4;
        first.count_end(planned_ns, .answered);
        first.count_end(planned_ns, .failed);
        first.count_end(planned_ns, .refused);
        first.count_end(planned_ns, .unanswered);
        first.count_error_at(planned_ns, .closed);
    }
    // The warm-up's error is counted nowhere, and its ends in the warm-up's counts alone.
    try testing.expectEqual(1, first.errors[@intFromEnum(ErrorKind.closed)]);
    first.close();
    const expected: plan.Counts = .{ .planned = 4, .answered = 1, .failed = 1, .refused = 1, .unanswered = 1, .queued = 0 };
    try testing.expectEqual(expected, first.counts);
    try testing.expectEqual(expected, first.warmup);
}

test "decision 23: the merge adds each row, and keeps its greatest latency and lateness" {
    first.init(&first_rows);
    second.init(&second_rows);
    first_rows[1] = .{ .planned = 2, .answered = 2, .latency_sum_ns = 300, .latency_max_ns = 200, .lateness_max_ns = 9 };
    second_rows[1] = .{ .planned = 3, .answered = 1, .failed = 2, .queued = 1, .latency_sum_ns = 50, .latency_max_ns = 50, .lateness_max_ns = 40 };
    second.warmup = .{ .planned = 7, .answered = 7 };
    first.preamble_errors[@intFromEnum(ErrorKind.refused)] = 1;
    second.preamble_errors[@intFromEnum(ErrorKind.refused)] = 2;
    first.drain_ns = 9;
    second.drain_ns = 4;
    first.merge(&second);
    // Decision 10: the workers drain at once, so the step's drain is the longest.
    try testing.expectEqual(9, first.drain_ns);
    // Decision 27: the causes of each worker's failed preambles add up.
    try testing.expectEqual(3, first.preamble_errors[@intFromEnum(ErrorKind.refused)]);
    const merged: Row = .{ .planned = 5, .answered = 3, .failed = 2, .queued = 1, .latency_sum_ns = 350, .latency_max_ns = 200, .lateness_max_ns = 40 };
    try testing.expectEqual(merged, first_rows[1]);
    try testing.expectEqual(Row{}, first_rows[0]);
    try testing.expectEqual(7, first.warmup.answered);
}

test "decision 34: a step's restart clears what the step counted, and keeps the preamble's counts" {
    first.init(&first_rows);
    first.preamble_requests = 4;
    first.preamble_failed = 1;
    first.preamble_errors[@intFromEnum(ErrorKind.timeout)] = 1;
    first.count_error(.preamble_failed);
    first.preamble_ns = 7_000;
    first.begin(5_000, constants.ns_per_s);
    first.latency.record(100_000);
    first.count_status(200);
    first.count_error(.closed);
    first_rows[2].planned = 3;
    first.counts = .{ .planned = 3, .answered = 1, .failed = 2, .refused = 0, .unanswered = 0, .queued = 0 };
    first.sent = 3;
    first.last_end_ns = 9_000;
    first.drain_ns = 5;
    first.cpu_ns = 11;
    // A later step has no warm-up, so it holds fewer rows.
    first.restart(first_rows[0..2]);
    try testing.expectEqual(2, first.rows.len);
    try testing.expectEqual(Row{}, first_rows[0]);
    try testing.expectEqual(3, first_rows[2].planned);
    try testing.expectEqual(0, first.latency.count);
    try testing.expectEqual(0, first.statuses[200]);
    try testing.expectEqual(0, first.errors[@intFromEnum(ErrorKind.closed)]);
    try testing.expectEqual(plan.Counts{}, first.counts);
    try testing.expectEqual(0, first.start_ns);
    try testing.expectEqual(0, first.sent + first.last_end_ns + first.drain_ns + first.cpu_ns);
    try testing.expectEqual(4, first.preamble_requests);
    try testing.expectEqual(1, first.preamble_failed);
    try testing.expectEqual(1, first.preamble_errors[@intFromEnum(ErrorKind.timeout)]);
    try testing.expectEqual(7_000, first.preamble_ns);
    // The cause of the failed preamble stays among the step's causes, as INV-1 reads them.
    try testing.expectEqual(1, first.errors[@intFromEnum(ErrorKind.preamble_failed)]);
    try testing.expect(first.holds_invariant());
}
