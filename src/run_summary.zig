//! The end of a run on the main thread (docs/design.md §9 and §11): it writes the report of the
//! step that the ladder reports (`run_ladder.zig`), which the ladder added and held to INV-1, and
//! judges which side was its limit. A run of one rate has one step.
const std = @import("std");
const assert = std.debug.assert;
const arguments = @import("arguments");
const plan = @import("plan");
const verdict = @import("verdict");
const report = @import("report");
const worker_module = @import("worker");
const constants = @import("constants.zig");
const memory = @import("memory.zig");
const ladder_module = @import("run_ladder.zig");

const Tally = worker_module.Tally;
const ErrorKind = worker_module.ErrorKind;

pub fn write(
    comptime Worker: type,
    context: anytype,
    options: *const arguments.Options,
    pattern: plan.Pattern,
    workers: []const *Worker,
    ladder: anytype,
) !u64 {
    assert(ladder.judged > 0 and ladder.reported_step < ladder.judged);
    const sum = ladder.reported;
    const step = &ladder.results[ladder.reported_step];
    // Each step's rows, one step after another (decision 34).
    const ran = ladder.rows[0..ladder.rows_used];
    const rows = try memory.slice(report.Second, ran.len);
    for (rows, ran) |*row, *counted| {
        inline for (@typeInfo(report.Second).@"struct".fields) |field| @field(row, field.name) = @field(counted, field.name);
    }
    var opened_at_start: u64 = 0;
    var opened_after_start: u64 = 0;
    for (workers) |made| {
        opened_at_start += made.opened_at_start;
        opened_after_start += made.opened_after_start;
    }
    const statuses = try memory.slice(report.StatusCount, worker_module.constants.status_codes);
    const errors = try memory.slice(report.ErrorCount, ErrorKind.count);
    const plan_ns = options.seconds * constants.ns_per_s;
    const counts = &sum.counts;
    const signals = ladder_module.signals_of(sum);
    const result: report.Result = .{
        .version = constants.version,
        .colibri_version = constants.colibri_version,
        .backend = worker_module.backend_name(),
        .protocol = @tagName(options.protocol),
        .rate = step.rate,
        .seconds = options.seconds,
        .connections = options.connections,
        .streams = options.streams,
        .pattern = pattern_of(pattern, options),
        .ladder = if (options.is_ladder()) try ladder_of(ladder, options) else null,
        .timeout_ns = options.timeout_ns,
        .opened_at_start = opened_at_start,
        .opened_after_start = opened_after_start,
        .method = options.method_named(),
        .request_headers = options.headers_count,
        .body_bytes = context.parts.body.len,
        .workers_asked = options.workers,
        .workers = @intCast(workers.len),
        .counts = .{
            .planned = counts.planned,
            .sent = sum.sent,
            .answered = counts.answered,
            .failed = counts.failed,
            .refused = counts.refused,
            .unanswered = counts.unanswered,
            .queued = counts.queued,
        },
        .warmup_seconds = step.warmup_seconds,
        .warmup = .{
            .planned = sum.warmup.planned,
            .sent = 0,
            .answered = sum.warmup.answered,
            .failed = sum.warmup.failed,
            .refused = sum.warmup.refused,
            .unanswered = sum.warmup.unanswered,
            .queued = sum.warmup.queued,
        },
        .per_second = rows,
        // From the start of the measured seconds to the plan's end or the last response,
        // whichever is later.
        .total_ns = step.total_ns,
        .plan_ns = plan_ns,
        .latency = &sum.latency,
        .from_send = &sum.from_send,
        .send_lateness = &sum.send_lateness,
        .send_lateness_not_queued = &sum.send_lateness_not_queued,
        .queue_wait = &sum.queue_wait,
        .statuses = named_statuses(&sum.statuses, statuses),
        .grpc = if (options.grpc) .{ .codes = sum.grpc_statuses, .missing = sum.grpc_missing } else null,
        .errors = named_errors(&sum.errors, errors),
        .preamble_requests = sum.preamble_requests,
        .preamble_ns = sum.preamble_ns,
        .worker_cpu_ns = ladder.reported_cpu_ns,
        .limit = verdict.judge(&signals),
        .signals = signals,
        .environment = environment_of(context, workers.len),
    };
    switch (options.format) {
        .json => try report.write_json(&result, context.out),
        // A terminal gets the report in color, laid out for it (decision 29).
        .text => if (context.forms.paint_out) try report.write_terminal(&result, context.out) else try report.write_text(&result, context.out),
    }
    return counts.answered;
}

/// The steps of a ladder that ran, as the report writes them (decision 34).
fn ladder_of(ladder: anytype, options: *const arguments.Options) !report.Ladder {
    const ran = ladder.ran();
    const steps = try memory.slice(report.LadderStep, ran.len);
    for (steps, ran) |*step, *result| {
        step.* = .{
            .rate = result.rate,
            .seconds = result.seconds,
            .warmup_seconds = result.warmup_seconds,
            .verdict = result.verdict,
            .requests = undefined,
            .total_ns = result.total_ns,
            .statuses_under_max = result.statuses_under_max,
            .latency_p50_ns = result.latency_p50_ns,
            .latency_p99_ns = result.latency_p99_ns,
            .latency_p99_9_ns = result.latency_p99_9_ns,
            .limit = result.limit,
            .drain_ns = result.drain_ns,
            .started_unix_ns = result.started_unix_ns,
            .statuses = named_statuses(&result.statuses, try memory.slice(report.StatusCount, nonzero(&result.statuses))),
            .errors = named_errors(&result.errors, try memory.slice(report.ErrorCount, nonzero(&result.errors))),
            .send_lateness_not_queued = result.send_lateness_not_queued,
            .signals = result.signals,
            .worker_cpu_ns = result.cpu_ns,
            .latency = result.latency,
        };
        inline for (@typeInfo(report.StepRequests).@"struct".fields) |field| {
            @field(step.requests, field.name) = @field(result.counts, field.name);
        }
    }
    return .{
        .bound = if (options.bound) |bound| .{ .percentile = bound.percentile.name(), .ns = bound.ns } else null,
        .steps = steps,
        .reported = ladder.reported_step,
        .highest_held = ladder.highest_held(),
        .stopped_by = if (ladder.stopped_by) |stopped_by| stopped_by.text() else null,
    };
}

/// The plan's pattern as the report writes it (decision 25).
fn pattern_of(pattern: plan.Pattern, options: *const arguments.Options) report.Pattern {
    return switch (pattern) {
        .even => .even,
        .bursts => |bursts| .{ .bursts = .{ .period_ns = bursts.period_ns, .count = bursts.count } },
        .ramp => |ramp| .{ .ramp = .{ .start_rate = options.rate, .end_rate = ramp.end_rate } },
        .random => |random| .{ .random = .{ .seed = random.seed } },
    };
}

/// The run's environment, with the cores of the workers that ran: a run of fewer connections
/// than `--cpus` names runs fewer workers.
fn environment_of(context: anytype, workers: usize) report.Environment {
    var held = context.environment;
    if (held.worker_cores) |cores| held.worker_cores = cores[0..workers];
    return held;
}

comptime {
    // The report names each code that a worker counts (decision 31).
    std.debug.assert(report.constants.grpc_codes == worker_module.constants.grpc_codes);
    // `-s` takes what a worker's clients hold, on each protocol (decision 2 as amended).
    std.debug.assert(arguments.constants.streams_max == worker_module.constants.streams_max);
    std.debug.assert(arguments.constants.streams_h11_max == worker_module.constants.streams_h11_max);
}

/// The counts over 0 of `counts`.
fn nonzero(counts: []const u64) usize {
    var count: usize = 0;
    for (counts) |each| count += @intFromBool(each > 0);
    return count;
}

/// Each status that a response carried, in rising order, from the responses of each status.
pub fn named_statuses(responses_of: *const [worker_module.constants.status_codes]u64, storage: []report.StatusCount) []const report.StatusCount {
    assert(storage.len >= nonzero(responses_of));
    var count: usize = 0;
    for (responses_of, 0..) |responses, status| {
        if (responses == 0) continue;
        storage[count] = .{ .status = @intCast(status), .count = responses };
        count += 1;
    }
    return storage[0..count];
}

/// Each cause that ended a request, by the name the output writes, from the requests of each.
pub fn named_errors(requests_of: *const [ErrorKind.count]u64, storage: []report.ErrorCount) []const report.ErrorCount {
    assert(storage.len >= nonzero(requests_of));
    var count: usize = 0;
    for (requests_of, 0..) |requests, kind| {
        if (requests == 0) continue;
        storage[count] = .{ .name = ErrorKind.name(@enumFromInt(kind)), .count = requests };
        count += 1;
    }
    return storage[0..count];
}

/// The tally of the test below, outside any stack frame: it holds five histograms.
threadlocal var test_sum: Tally align(@alignOf(Tally)) = undefined;
threadlocal var test_rows: [1]worker_module.Row align(@alignOf(worker_module.Row)) = undefined;

test "design §11.1: the report names each status and each cause that has a count" {
    test_sum.init(&test_rows);
    test_sum.count_status(503);
    test_sum.count_status(200);
    test_sum.count_status(200);
    test_sum.count_error(.queue_full);
    test_sum.count_error(.closed);
    var statuses: [worker_module.constants.status_codes]report.StatusCount = undefined;
    var errors: [ErrorKind.count]report.ErrorCount = undefined;
    const named = named_statuses(&test_sum.statuses, &statuses);
    try std.testing.expectEqual(2, named.len);
    try std.testing.expectEqual(200, named[0].status);
    try std.testing.expectEqual(2, named[0].count);
    try std.testing.expectEqual(503, named[1].status);
    const causes = named_errors(&test_sum.errors, &errors);
    try std.testing.expectEqual(2, nonzero(&test_sum.statuses));
    try std.testing.expectEqual(2, causes.len);
    try std.testing.expectEqualStrings("closed", causes[0].name);
    try std.testing.expectEqualStrings("queue full", causes[1].name);
    try std.testing.expectEqual(1, causes[1].count);
}
