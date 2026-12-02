//! The end of a run on the main thread (docs/design.md §9 and §11): it adds the workers'
//! tallies, holds the sum to INV-1, judges which side was the limit, and writes the report.
const std = @import("std");
const assert = std.debug.assert;
const arguments = @import("arguments");
const plan = @import("plan");
const verdict = @import("verdict");
const report = @import("report");
const worker_module = @import("worker");
const constants = @import("constants.zig");
const memory = @import("memory.zig");

const Tally = worker_module.Tally;
const ErrorKind = worker_module.ErrorKind;

pub fn write(
    comptime Worker: type,
    context: anytype,
    options: *const arguments.Options,
    pattern: plan.Pattern,
    workers: []const *Worker,
    start_ns: u64,
) !u64 {
    const seconds = options.warmup_seconds + options.seconds;
    const sum = try memory.one(Tally);
    sum.init(try memory.slice(worker_module.Row, seconds));
    const cpu_ns = try memory.slice(u64, workers.len);
    for (workers, cpu_ns) |made, *cpu| {
        sum.merge(&made.tally);
        cpu.* = made.tally.cpu_ns;
    }
    // INV-1 (docs/design.md §2): the report halts when a planned request ended in no way, or in
    // two.
    // or when the measured seconds and the warm-up together do not hold the plan's requests.
    if (!sum.holds_invariant() or sum.counts.planned + sum.warmup.planned != pattern.requests(options.rate, seconds)) {
        std.debug.panic("paila: INV-1 does not hold: {any} after a warm-up of {any}", .{ sum.counts, sum.warmup });
    }
    // The measured seconds start after the warm-up (decision 23).
    const measured_ns = start_ns + options.warmup_seconds * constants.ns_per_s;
    const rows = try memory.slice(report.Second, seconds);
    for (rows, sum.rows) |*row, *counted| {
        inline for (@typeInfo(report.Second).@"struct".fields) |field| @field(row, field.name) = @field(counted, field.name);
    }
    const statuses = try memory.slice(report.StatusCount, worker_module.constants.status_codes);
    const errors = try memory.slice(report.ErrorCount, ErrorKind.count);
    const plan_ns = options.seconds * constants.ns_per_s;
    const counts = &sum.counts;
    // What the verdict reads (design §9): the sends of the tool's own, and the late ones.
    const signals: verdict.Signals = .{
        .sent_not_queued = sum.send_lateness_not_queued.count,
        .late_not_queued = sum.send_lateness_not_queued.count_from(verdict.constants.tool_lateness_ns_max),
        .lateness_not_queued_p99_9_ns = sum.send_lateness_not_queued.percentile_ns(.p99_9),
        .planned = counts.planned,
        .queued = counts.queued,
        .refused = counts.refused,
        .waited_for_connection = sum.waited_for_connection,
    };
    const result: report.Result = .{
        .version = constants.version,
        .colibri_version = constants.colibri_version,
        .backend = worker_module.backend_name(),
        .protocol = @tagName(options.protocol),
        .rate = options.rate,
        .seconds = options.seconds,
        .connections = options.connections,
        .streams = options.streams,
        .pattern = pattern_of(pattern, options),
        .timeout_ns = options.timeout_ns,
        .opened_at_start = sum.opened_at_start,
        .opened_after_start = sum.opened_after_start,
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
        .warmup_seconds = options.warmup_seconds,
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
        .total_ns = @max(measured_ns + plan_ns, sum.last_end_ns) - measured_ns,
        .plan_ns = plan_ns,
        .latency = &sum.latency,
        .from_send = &sum.from_send,
        .send_lateness = &sum.send_lateness,
        .send_lateness_not_queued = &sum.send_lateness_not_queued,
        .queue_wait = &sum.queue_wait,
        .statuses = named_statuses(sum, statuses),
        .grpc = if (options.grpc) .{ .codes = sum.grpc_statuses, .missing = sum.grpc_missing } else null,
        .errors = named_errors(sum, errors),
        .preamble_requests = sum.preamble_requests,
        .preamble_ns = sum.preamble_ns,
        .worker_cpu_ns = cpu_ns,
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
}

/// Each status that a response carried, in rising order.
pub fn named_statuses(sum: *const Tally, room: []report.StatusCount) []const report.StatusCount {
    var count: usize = 0;
    for (sum.statuses, 0..) |responses, status| {
        if (responses == 0) continue;
        room[count] = .{ .status = @intCast(status), .count = responses };
        count += 1;
    }
    return room[0..count];
}

/// Each cause that ended a request, by the name the output writes.
pub fn named_errors(sum: *const Tally, room: []report.ErrorCount) []const report.ErrorCount {
    var count: usize = 0;
    for (sum.errors, 0..) |requests, kind| {
        if (requests == 0) continue;
        room[count] = .{ .name = ErrorKind.name(@enumFromInt(kind)), .count = requests };
        count += 1;
    }
    return room[0..count];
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
    const named = named_statuses(&test_sum, &statuses);
    try std.testing.expectEqual(2, named.len);
    try std.testing.expectEqual(200, named[0].status);
    try std.testing.expectEqual(2, named[0].count);
    try std.testing.expectEqual(503, named[1].status);
    const causes = named_errors(&test_sum, &errors);
    try std.testing.expectEqual(2, causes.len);
    try std.testing.expectEqualStrings("closed", causes[0].name);
    try std.testing.expectEqualStrings("queue full", causes[1].name);
    try std.testing.expectEqual(1, causes[1].count);
}
