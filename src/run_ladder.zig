//! The steps of a run on the main thread (docs/design.md §5, decision 34). After each step it
//! adds the workers' tallies, holds the sum to INV-1, judges the step, and stores the start of the
//! next step or `no_start`. A run of one rate is a ladder of one step, which no bound judges.
const std = @import("std");
const assert = std.debug.assert;
const arguments = @import("arguments");
const plan = @import("plan");
const report = @import("report");
const verdict = @import("verdict");
const worker_module = @import("worker");
const constants = @import("constants.zig");
const memory = @import("memory.zig");
const system_clock = @import("system_clock.zig");

const Tally = worker_module.Tally;
const Row = worker_module.Row;
/// The histogram of a tally's latency, which the `histogram` module defines.
const Histogram = @FieldType(Tally, "latency");
const ErrorKind = worker_module.ErrorKind;

/// What one step of a run did, as the output writes it.
pub const StepResult = struct {
    rate: u64,
    /// The step's plan seconds and its warm-up's, which only the first step has.
    seconds: u32,
    warmup_seconds: u32,
    /// The step's verdict under the bound, or null with no bound.
    verdict: ?verdict.StepVerdict,
    counts: plan.Counts,
    /// From the step's first measured instant to its plan's end or its last response.
    total_ns: u64,
    /// No response had a status past `ladder_status_max`.
    statuses_under_max: bool,
    latency_p50_ns: u64,
    latency_p99_ns: u64,
    latency_p99_9_ns: u64,
    limit: verdict.Limit,
    drain_ns: u64,
    /// The step's rows in the run's rows: its warm-up's first.
    rows: []const Row,
    /// What the output writes of the step alone (decision 34 as amended): its first measured
    /// instant in nanoseconds since 1970, its statuses and causes, its own send lateness, what
    /// the verdict read, and each worker's CPU time.
    started_unix_ns: u64,
    statuses: [worker_module.constants.status_codes]u64,
    errors: [ErrorKind.count]u64,
    send_lateness_not_queued: report.OwnPercentiles,
    signals: verdict.Signals,
    cpu_ns: []const u64,
    /// The step's latency histogram, which the ladder keeps past the next step's sum (decision 34
    /// as amended on 2026-12-20).
    latency: *const Histogram,
};

/// Why a ladder with a bound stopped (decision 34): a step broke the bound, a step broke a rule
/// of its requests, the verdict named the tool, or each step held.
pub const StoppedBy = enum {
    bound,
    requests,
    tool,
    last,

    pub fn text(stopped_by: StoppedBy) []const u8 {
        return @tagName(stopped_by);
    }
};

/// The rate of each step and its requests over all workers: the first step's hold its
/// warm-up's.
pub fn steps_of(options: *const arguments.Options, pattern: plan.Pattern, storage: []worker_module.Step) []const worker_module.Step {
    const rates = options.rates();
    assert(storage.len >= rates.len);
    for (rates, storage[0..rates.len], 0..) |rate, *step, index| {
        const seconds = if (index == 0) options.warmup_seconds + options.seconds else options.seconds;
        step.* = .{ .rate = rate, .count = pattern.requests(rate, seconds) };
    }
    return storage[0..rates.len];
}

/// The time of a step whose sum is `sum` and whose plan lasts `plan_ns` past its warm-up: from its
/// first measured instant to its plan's end or its last response, whichever is later.
pub fn total_ns_of(sum: *const Tally, plan_ns: u64) u64 {
    return @max(sum.measure_from_ns + plan_ns, sum.last_end_ns) - sum.measure_from_ns;
}

/// What the verdict reads of a step's sum (design §9): the sends of the tool's own, and the late
/// ones.
pub fn signals_of(sum: *const Tally) verdict.Signals {
    return .{
        .sent_not_queued = sum.send_lateness_not_queued.count,
        .late_not_queued = sum.send_lateness_not_queued.count_from(verdict.constants.tool_lateness_ns_max),
        .lateness_not_queued_p99_9_ns = sum.send_lateness_not_queued.percentile_ns(.p99_9),
        .planned = sum.counts.planned,
        .queued = sum.counts.queued,
        .refused = sum.counts.refused,
        .waited_for_connection = sum.waited_for_connection,
    };
}

/// The responses of a sum whose status passed `ladder_status_max`.
pub fn statuses_past_max(sum: *const Tally) u64 {
    var count: u64 = 0;
    for (sum.statuses[verdict.constants.ladder_status_max + 1 ..]) |responses| count += responses;
    return count;
}

/// The latency of a sum at the bound's percentile.
pub fn bound_percentile_ns(sum: *const Tally, percentile: arguments.BoundPercentile) u64 {
    return sum.latency.percentile_ns(switch (percentile) {
        .p50 => .p50,
        .p90 => .p90,
        .p99 => .p99,
        .p99_9 => .p99_9,
    });
}

/// The state of a run's steps on the main thread. `wait` and `poll` read the workers.
pub const Ladder = struct {
    io: std.Io,
    steps: []const worker_module.Step,
    warmup_seconds: u32,
    seconds: u32,
    bound: ?arguments.Bound,
    start: *std.atomic.Value(u64),
    /// The rows of each step, one after another, the first step's warm-up first.
    rows: []Row,
    rows_used: usize,
    results: []StepResult,
    /// The steps judged, which is the index of the next step to judge.
    judged: u32,
    /// The sum of the step judged last, and the sum of the step that the output reports, with
    /// each worker's CPU time in each.
    current: *Tally,
    reported: *Tally,
    current_cpu_ns: []u64,
    reported_cpu_ns: []u64,
    reported_step: u32,
    stopped_by: ?StoppedBy,
    /// The ladder starts no step after the last one judged: a step broke a rule, or a worker's
    /// loop failed.
    stopped: bool,
    /// The reading of the main thread's clock from which it reads the workers each `poll_ms`,
    /// since the plan of a step that a step follows has ended by then.
    poll_from_ms: u64,
    /// The system's clock less the loops' clock, which turns a step's first instant into
    /// nanoseconds since 1970 (decision 34 as amended).
    real_minus_loop_ns: i128,
    /// Each worker's CPU time in each step: the workers of step 0, then of step 1, and so on.
    steps_cpu_ns: []u64,
    /// The latency histogram of each step, since `current` holds one step's sum alone.
    steps_latency: []Histogram,

    /// Maps the sums and the rows of the run's steps, once the main thread stored the first
    /// step's start.
    pub fn init(
        ladder: *Ladder,
        io: std.Io,
        workers: usize,
        options: *const arguments.Options,
        steps: []const worker_module.Step,
        start: *std.atomic.Value(u64),
    ) !void {
        assert(steps.len == options.rates().len and steps.len > 0 and workers > 0);
        ladder.* = .{
            .io = io,
            .steps = steps,
            .warmup_seconds = options.warmup_seconds,
            .seconds = options.seconds,
            .bound = options.bound,
            .start = start,
            .rows = try memory.slice(Row, options.warmup_seconds + options.seconds * steps.len),
            .rows_used = 0,
            .results = try memory.slice(StepResult, steps.len),
            .judged = 0,
            .current = try memory.one(Tally),
            .reported = try memory.one(Tally),
            .current_cpu_ns = try memory.slice(u64, workers),
            .reported_cpu_ns = try memory.slice(u64, workers),
            .reported_step = 0,
            .stopped_by = null,
            .stopped = false,
            .poll_from_ms = std.math.maxInt(u64),
            .real_minus_loop_ns = system_clock.real_minus_loop_ns(io),
            .steps_cpu_ns = try memory.slice(u64, steps.len * workers),
            .steps_latency = try memory.slice(Histogram, steps.len),
        };
        ladder.started(0);
    }

    /// The main thread stored the start of step `index`.
    fn started(ladder: *Ladder, index: u32) void {
        if (index + 1 == ladder.steps.len) {
            ladder.poll_from_ms = std.math.maxInt(u64);
            return;
        }
        const seconds = ladder.seconds + if (index == 0) ladder.warmup_seconds else 0;
        ladder.poll_from_ms = system_clock.awake_ms(ladder.io) + seconds * constants.ms_per_s;
    }

    /// No step is left to judge, or none to start.
    pub fn finished(ladder: *const Ladder) bool {
        return ladder.stopped or ladder.judged == ladder.steps.len;
    }

    /// The steps that ran and were judged.
    pub fn ran(ladder: *const Ladder) []const StepResult {
        return ladder.results[0..ladder.judged];
    }

    /// The highest step that held, or null when none held or no bound judged them.
    pub fn highest_held(ladder: *const Ladder) ?u32 {
        if (ladder.judged == 0 or ladder.results[0].verdict != .held) return null;
        return ladder.reported_step;
    }

    fn stop(ladder: *Ladder) void {
        ladder.stopped = true;
        ladder.start.store(worker_module.no_start, .release);
    }

    /// Makes the step judged last the one the output reports. The sum it replaces holds the
    /// next step.
    fn keep_reported(ladder: *Ladder, index: u32) void {
        std.mem.swap(*Tally, &ladder.current, &ladder.reported);
        std.mem.swap([]u64, &ladder.current_cpu_ns, &ladder.reported_cpu_ns);
        ladder.reported_step = index;
    }
};

/// What the progress sleeps through: one short step of the ladder's wait, over `workers`.
pub fn Waiter(comptime Worker: type) type {
    return struct {
        ladder: *Ladder,
        workers: []const *Worker,

        pub fn wait(waiter: *const @This()) void {
            wait_step(waiter.ladder, waiter.workers);
        }
    };
}

/// Sleeps `progress_step_ms`, and judges each step that ended. Near the end of a step that a step
/// follows, it reads the workers each `poll_ms`, so the next step starts a few milliseconds after
/// the last worker's drain.
pub fn wait_step(ladder: *Ladder, workers: anytype) void {
    if (ladder.finished() or system_clock.awake_ms(ladder.io) < ladder.poll_from_ms) {
        system_clock.sleep_ms(ladder.io, constants.progress_step_ms);
        return poll(ladder, workers);
    }
    for (0..constants.progress_step_ms / constants.poll_ms) |_| {
        system_clock.sleep_ms(ladder.io, constants.poll_ms);
        poll(ladder, workers);
    }
}

/// Judges the next step once each worker ended it, and then stores the start of the step after
/// it, or `no_start`. A worker whose loop ended before it ended the step stops the ladder.
pub fn poll(ladder: *Ladder, workers: anytype) void {
    if (ladder.finished()) return;
    const index = ladder.judged;
    var latest_ns: u64 = 0;
    for (workers) |made| {
        if (made.steps_ended.load(.acquire) > index) {
            latest_ns = @max(latest_ns, made.ready_ns.load(.acquire));
            continue;
        }
        if (made.done.load(.acquire)) return ladder.stop();
        return;
    }
    judge(ladder, workers, index);
    ladder.judged += 1;
    if (ladder.judged == ladder.steps.len) return;
    if (ladder.stopped_by != null) return ladder.stop();
    ladder.start.store(latest_ns + worker_module.constants.start_margin_ns, .release);
    ladder.started(ladder.judged);
}

/// Adds the workers' tallies of step `index`, holds the sum to INV-1, and judges it.
fn judge(ladder: *Ladder, workers: anytype, index: u32) void {
    const warmup_seconds = if (index == 0) ladder.warmup_seconds else 0;
    const seconds = warmup_seconds + ladder.seconds;
    const rows = ladder.rows[ladder.rows_used..][0..seconds];
    ladder.rows_used += seconds;
    const sum = ladder.current;
    sum.init(rows);
    for (workers, ladder.current_cpu_ns) |made, *cpu_ns| {
        sum.merge(&made.tally);
        cpu_ns.* = made.tally.cpu_ns;
    }
    // INV-1 (docs/design.md §2): the run halts when a planned request ended in no way, or in
    // two, or when the step's seconds do not hold its requests.
    if (!sum.holds_invariant() or sum.counts.planned + sum.warmup.planned != ladder.steps[index].count) {
        std.debug.panic("paila: INV-1 does not hold in step {d}: {any} after a warm-up of {any}", .{ index, sum.counts, sum.warmup });
    }
    const cpu_ns = ladder.steps_cpu_ns[index * ladder.current_cpu_ns.len ..][0..ladder.current_cpu_ns.len];
    @memcpy(cpu_ns, ladder.current_cpu_ns);
    ladder.steps_latency[index] = sum.latency;
    const result = &ladder.results[index];
    result_of(ladder, index, warmup_seconds, rows, cpu_ns, result);
    if (result.verdict) |step_verdict| ladder.stopped_by = stopped_by_of(step_verdict, index + 1 == ladder.steps.len);
    // Decision 34, rule 8: the output reports the highest step that held, or the first.
    if (index == 0 or result.verdict == .held) ladder.keep_reported(index);
}

/// Writes what step `index` did into `result`, which holds the step's statuses in place.
fn result_of(ladder: *const Ladder, index: u32, warmup_seconds: u32, rows: []const Row, cpu_ns: []const u64, result: *StepResult) void {
    const sum = ladder.current;
    const rate = ladder.steps[index].rate;
    const total_ns = total_ns_of(sum, @as(u64, ladder.seconds) * constants.ns_per_s);
    const signals = signals_of(sum);
    const limit = verdict.judge(&signals);
    const past_max = statuses_past_max(sum);
    const step_verdict: ?verdict.StepVerdict = if (ladder.bound) |bound| verdict.judge_step(&.{
        .rate = rate,
        .total_ns = total_ns,
        .planned = sum.counts.planned,
        .answered = sum.counts.answered,
        .statuses_past_max = past_max,
        .percentile_ns = bound_percentile_ns(sum, bound.percentile),
        .bound_ns = bound.ns,
        .limit = limit,
    }) else null;
    result.* = .{
        .rate = rate,
        .seconds = ladder.seconds,
        .warmup_seconds = warmup_seconds,
        .verdict = step_verdict,
        .counts = sum.counts,
        .total_ns = total_ns,
        .statuses_under_max = past_max == 0,
        .latency_p50_ns = sum.latency.percentile_ns(.p50),
        .latency_p99_ns = sum.latency.percentile_ns(.p99),
        .latency_p99_9_ns = sum.latency.percentile_ns(.p99_9),
        .limit = limit,
        .drain_ns = sum.drain_ns,
        .rows = rows,
        .started_unix_ns = unix_ns_of(sum.measure_from_ns, ladder.real_minus_loop_ns),
        .statuses = sum.statuses,
        .errors = sum.errors,
        .send_lateness_not_queued = .{
            .p50_ns = sum.send_lateness_not_queued.percentile_ns(.p50),
            .p99_ns = sum.send_lateness_not_queued.percentile_ns(.p99),
            .p99_9_ns = signals.lateness_not_queued_p99_9_ns,
            .max_ns = sum.send_lateness_not_queued.max_ns,
        },
        .signals = signals,
        .cpu_ns = cpu_ns,
        .latency = &ladder.steps_latency[index],
    };
}

/// An instant of the loops' clock as nanoseconds since 1970, from the difference of the two
/// clocks (decision 34 as amended).
/// A system clock set before 1970 gives 0.
pub fn unix_ns_of(loop_ns: u64, real_minus_loop_ns: i128) u64 {
    const unix_ns = @as(i128, loop_ns) + real_minus_loop_ns;
    return @intCast(std.math.clamp(unix_ns, 0, std.math.maxInt(u64)));
}

/// What stopped the ladder after a step judged `step_verdict`, the last step when `last`: null
/// while it goes on.
pub fn stopped_by_of(step_verdict: verdict.StepVerdict, last: bool) ?StoppedBy {
    return switch (step_verdict) {
        .held => if (last) .last else null,
        .bound => .bound,
        .requests => .requests,
        .tool => .tool,
    };
}

const testing = std.testing;

test "decision 34: a step that breaks a rule stops the ladder, and the last step that holds ends it" {
    try testing.expectEqual(null, stopped_by_of(.held, false));
    try testing.expectEqual(StoppedBy.last, stopped_by_of(.held, true).?);
    try testing.expectEqual(StoppedBy.bound, stopped_by_of(.bound, false).?);
    try testing.expectEqual(StoppedBy.requests, stopped_by_of(.requests, true).?);
    try testing.expectEqual(StoppedBy.tool, stopped_by_of(.tool, false).?);
}

test "decision 34 as amended: a step's instant on the loops' clock reads as seconds since 1970" {
    // A loop that started 10 s after boot, on a system whose clock read 1,764,849,600 s then.
    const real_minus_loop_ns: i128 = 1_764_849_590 * constants.ns_per_s;
    try testing.expectEqual(1_764_849_600 * constants.ns_per_s + 250, unix_ns_of(10 * constants.ns_per_s + 250, real_minus_loop_ns));
    try testing.expectEqual(0, unix_ns_of(10, -20));
}

test "decision 34: each step plans its rate over its seconds, the first step's warm-up with it" {
    var refusal: arguments.Refusal = .{};
    const options = try arguments.parse(&.{ "-r", "10,20,40", "-d", "3s", "--warmup", "2s", "-c", "1", "http://h/" }, &refusal);
    var storage: [arguments.constants.ladder_steps_max]worker_module.Step = undefined;
    const steps = steps_of(&options, .even, &storage);
    try testing.expectEqual(3, steps.len);
    try testing.expectEqual(worker_module.Step{ .rate = 10, .count = 50 }, steps[0]);
    try testing.expectEqual(worker_module.Step{ .rate = 20, .count = 60 }, steps[1]);
    try testing.expectEqual(worker_module.Step{ .rate = 40, .count = 120 }, steps[2]);
    const single = try arguments.parse(&.{ "-r", "10", "-d", "3s", "-c", "1", "http://h/" }, &refusal);
    try testing.expectEqual(1, steps_of(&single, .even, &storage).len);
}

/// A worker as `judge` reads one, outside any stack frame: its tally holds five histograms.
const TestWorker = struct { tally: Tally };
threadlocal var test_worker: TestWorker align(@alignOf(TestWorker)) = undefined;
threadlocal var test_rows: [1]Row align(@alignOf(Row)) = undefined;

test "decision 34 as amended: the ladder keeps each step's latency histogram past the next steps" {
    var refusal: arguments.Refusal = .{};
    const options = try arguments.parse(&.{ "-r", "2,3,5", "-d", "1s", "-c", "1", "http://h/" }, &refusal);
    var storage: [arguments.constants.ladder_steps_max]worker_module.Step = undefined;
    var start: std.atomic.Value(u64) = .init(1);
    var ladder: Ladder = undefined;
    try ladder.init(std.testing.io, 1, &options, steps_of(&options, .even, &storage), &start);
    const workers = [_]*const TestWorker{&test_worker};
    const latencies_ns = [_]u64{ 101_000, 2_104_000, 50_000_000 };
    for (latencies_ns, 0..) |latency_ns, index| {
        // The tally of a step of one second, whose requests each got a response after `latency_ns`.
        const tally = &test_worker.tally;
        tally.init(&test_rows);
        tally.begin(1, 0);
        for (0..ladder.steps[index].count) |_| {
            tally.row(1).planned += 1;
            tally.count_end(1, .answered);
            tally.count_status(200);
            tally.latency.record(latency_ns);
        }
        tally.last_end_ns = 1 + latency_ns;
        tally.close();
        judge(&ladder, &workers, @intCast(index));
        ladder.judged += 1;
    }
    // Each step's histogram holds its own responses still, at its own latency.
    for (ladder.ran(), latencies_ns, [_]u64{ 2, 3, 5 }) |*result, latency_ns, count| {
        try testing.expectEqual(count, result.latency.count);
        try testing.expectEqual(result.latency_p50_ns, result.latency.percentile_ns(.p50));
        try testing.expectEqual(latency_ns, result.latency.max_ns);
    }
}
