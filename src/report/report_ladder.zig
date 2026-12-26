//! A ladder's parts of the output (docs/design.md §11, decision 34): the JSON's `ladder`, the step
//! of each row of `perSecond`, and the table of the steps in the text and in a terminal.
const std = @import("std");
const assert = std.debug.assert;
const verdict = @import("verdict");
const constants = @import("constants.zig");
const format = @import("report_format.zig");
const json_part = @import("report_json.zig");
const paint = @import("report_paint.zig");
const report = @import("report.zig");

const Writer = std.Io.Writer;
const Result = report.Result;
const Ladder = report.Ladder;
const LadderStep = report.LadderStep;
const Color = constants.Color;

/// The JSON's `ladder`: `null` for a run of one rate.
pub fn json(ladder: ?*const Ladder, writer: *Writer) Writer.Error!void {
    const held = ladder orelse return writer.writeAll("    \"ladder\": null,\n");
    try writer.writeAll("    \"ladder\": {\n      \"bound\": ");
    if (held.bound) |bound| {
        try writer.print("{{ \"percentile\": \"{s}\", \"seconds\": ", .{bound.percentile});
        try format.seconds(writer, bound.ns);
        try writer.writeAll(" }");
    } else try writer.writeAll("null");
    try writer.print(",\n      \"reported\": {d}, \"highestHeld\": ", .{held.steps[held.reported].rate});
    if (held.highest_held) |index| try writer.print("{d}", .{held.steps[index].rate}) else try writer.writeAll("null");
    try writer.writeAll(", \"stoppedBy\": ");
    if (held.stopped_by) |name| try writer.print("\"{s}\"", .{name}) else try writer.writeAll("null");
    try writer.writeAll(",\n      \"steps\": [");
    for (held.steps, 0..) |*step, index| {
        try writer.writeAll(if (index == 0) "\n        " else ",\n        ");
        try json_step(step, writer);
    }
    try writer.writeAll("\n      ]\n    },\n");
}

fn json_step(step: *const LadderStep, writer: *Writer) Writer.Error!void {
    try writer.print("{{ \"rate\": {d}, \"seconds\": {d}, \"held\": ", .{ step.rate, step.seconds });
    if (step.verdict) |judged| try writer.print("{}", .{judged == .held}) else try writer.writeAll("null");
    const reached = step.reached_milli();
    try writer.print(", \"requestsPerSec\": {d}.{d:0>3}, ", .{ reached / constants.per_mille, reached % constants.per_mille });
    const requests = &step.requests;
    try writer.print("\"requests\": {{ \"planned\": {d}, \"answered\": {d}, \"failed\": {d}, \"refused\": {d}, \"unanswered\": {d}, \"queued\": {d} }}, ", .{
        requests.planned, requests.answered, requests.failed, requests.refused, requests.unanswered, requests.queued,
    });
    try writer.print("\"statusUnder400\": {}, \"latencyPercentiles\": {{ \"p50\": ", .{step.statuses_under_max});
    try format.seconds(writer, step.latency_p50_ns);
    try writer.writeAll(", \"p99\": ");
    try format.seconds(writer, step.latency_p99_ns);
    try writer.writeAll(", \"p99.9\": ");
    try format.seconds(writer, step.latency_p99_9_ns);
    try writer.print(" }}, \"limit\": \"{s}\", \"drainSeconds\": ", .{step.limit.text()});
    try format.seconds(writer, step.drain_ns);
    try own_members(step, writer);
    try writer.writeAll(" }");
}

/// The members of a run that describe the step alone, each on a line of its own (decision 34 as
/// amended): its first measured instant in seconds since 1970, then the run's members. The last
/// one is the step's latency histogram, in the form of the run's `histograms.latency`.
fn own_members(step: *const LadderStep, writer: *Writer) Writer.Error!void {
    const indent = ",\n          ";
    try writer.print("{s}\"started\": ", .{indent});
    try format.seconds(writer, step.started_unix_ns);
    try writer.print("{s}\"statusCodeDistribution\": ", .{indent});
    try json_part.status_counts(step.statuses, writer);
    try writer.print("{s}\"errorDistribution\": ", .{indent});
    try json_part.error_counts(step.errors, writer);
    try writer.print("{s}\"sendLatenessNotQueuedPercentiles\": ", .{indent});
    try json_part.own_percentiles(&step.send_lateness_not_queued, writer);
    try writer.print("{s}\"limitSignals\": ", .{indent});
    try json_part.limit_signals(&step.signals, writer);
    try writer.print("{s}\"workerCpu\": ", .{indent});
    try json_part.worker_cpu(step.worker_cpu_ns, @as(u64, step.seconds) * constants.ns_per_s, writer);
    // The step's latency alone: the two histograms of the tool's own times stay the run's.
    try writer.print("{s}\"histograms\": {{ \"latency\": [", .{indent});
    try json_part.counters(step.latency, writer);
    try writer.writeAll("] }");
}

/// What a row of `perSecond` belongs to: its step, from 0, its second in the step, from 1, and
/// whether it is a second of the warm-up.
pub const RowPlace = struct { step: usize, second: usize, warmup: bool };

/// Walks the rows of `perSecond` in order, and names the place of each.
pub const Rows = struct {
    ladder: ?*const Ladder,
    /// The warm-up of a run of one rate.
    warmup_seconds: u32,
    step: usize = 0,
    /// The index of the step's first row.
    first: usize = 0,

    pub fn init(result: *const Result) Rows {
        return .{ .ladder = if (result.ladder) |*ladder| ladder else null, .warmup_seconds = result.warmup_seconds };
    }

    /// The place of row `index`, which follows the row the last call named.
    pub fn place(rows: *Rows, index: usize) RowPlace {
        const ladder = rows.ladder orelse return .{ .step = 0, .second = index + 1, .warmup = index < rows.warmup_seconds };
        assert(index >= rows.first);
        if (index - rows.first == ladder.rows(rows.step)) {
            rows.step += 1;
            rows.first = index;
        }
        assert(rows.step < ladder.steps.len and index - rows.first < ladder.rows(rows.step));
        const second = index - rows.first;
        return .{ .step = rows.step, .second = second + 1, .warmup = second < ladder.steps[rows.step].warmup_seconds };
    }
};

/// The table of the steps, under the rates, in the text (`painted` false) and in a terminal: a
/// row for each step, and a line that names the highest rate held under the bound.
pub fn table(result: *const Result, painted: bool, writer: *Writer) Writer.Error!void {
    const ladder = &(result.ladder orelse return);
    // The text puts a blank line before the table, and a terminal one after it, as each does
    // after its rates.
    if (!painted) try writer.writeAll("\n");
    try label(writer, "ladder", painted);
    try dim(writer, painted, true);
    const names = [_][]const u8{ "rate", "reached", "p50", "p99", "p99.9" };
    for (names, 0..) |name, index| try cell(writer, name, index + 1 == names.len and ladder.bound == null);
    if (ladder.bound != null) try writer.writeAll("held");
    try dim(writer, painted, false);
    try writer.writeAll("\n");
    for (ladder.steps, 0..) |*step, index| try step_row(step, index == ladder.reported, painted, writer);
    if (ladder.bound) |bound| try highest(ladder, &bound, painted, writer);
    if (painted) try writer.writeAll("\n");
}

fn step_row(step: *const LadderStep, reported: bool, painted: bool, writer: *Writer) Writer.Error!void {
    try paint.spaces(writer, constants.indent_columns + constants.label_columns);
    var buffer: [constants.number_bytes_max]u8 = undefined;
    // The step that the other numbers describe is bold.
    if (painted and reported) try writer.writeAll(paint.bold_on);
    try padded(writer, paint.text_of(&buffer, format.count, step.rate));
    if (painted and reported) try writer.writeAll(paint.reset);
    try padded(writer, paint.text_of(&buffer, format.count, step.reached_milli() / constants.per_mille));
    const latencies = [_]u64{ step.latency_p50_ns, step.latency_p99_ns, step.latency_p99_9_ns };
    for (latencies, 0..) |value_ns, index| {
        try cell(writer, paint.text_of(&buffer, format.duration, value_ns), index + 1 == latencies.len and step.verdict == null);
    }
    if (step.verdict) |judged| try held_cell(judged, painted, writer);
    try writer.writeAll("\n");
}

/// `yes` for a step that held, or `no` and the rule it broke.
fn held_cell(judged: verdict.StepVerdict, painted: bool, writer: *Writer) Writer.Error!void {
    const held = judged == .held;
    if (painted) try paint.color(writer, if (held) .green else .red);
    try writer.writeAll(if (held) "yes" else "no: ");
    if (!held) try writer.writeAll(judged.text());
    if (painted) try writer.writeAll(paint.reset);
}

/// The highest rate that held under the bound: a floor, with ≥, when the tool stopped the ladder.
fn highest(ladder: *const Ladder, bound: *const report.Bound, painted: bool, writer: *Writer) Writer.Error!void {
    try label(writer, "highest", painted);
    const tool = if (ladder.stopped_by) |name| std.mem.eql(u8, name, verdict.StepVerdict.tool.text()) else false;
    if (ladder.highest_held) |index| {
        if (painted) try writer.writeAll(paint.bold_on);
        if (tool) try writer.writeAll("≥ ");
        try format.count(writer, ladder.steps[index].rate);
        try writer.writeAll(" req/s");
        if (painted) try writer.writeAll(paint.reset);
        try writer.writeAll(" held");
    } else try writer.writeAll("no step held");
    try writer.print(" with {s} under ", .{bound.percentile});
    try format.duration(writer, bound.ns);
    if (tool) {
        try writer.writeAll(": the tool was the limit at ");
        try format.count(writer, ladder.steps[ladder.steps.len - 1].rate);
        try writer.writeAll(" req/s");
    }
    try writer.writeAll("\n");
}

fn label(writer: *Writer, text: []const u8, painted: bool) Writer.Error!void {
    if (painted) return paint.label(writer, text);
    try paint.spaces(writer, constants.indent_columns);
    try writer.writeAll(text);
    try paint.spaces(writer, constants.label_columns -| paint.columns(text));
}

fn dim(writer: *Writer, painted: bool, on: bool) Writer.Error!void {
    if (!painted) return;
    if (on) try paint.color(writer, .dim) else try writer.writeAll(paint.reset);
}

/// `value`, and the spaces to `value_columns` when a column follows it.
fn cell(writer: *Writer, value: []const u8, last: bool) Writer.Error!void {
    if (last) return writer.writeAll(value);
    try padded(writer, value);
}

/// `value` and the spaces to `value_columns`.
fn padded(writer: *Writer, value: []const u8) Writer.Error!void {
    try writer.writeAll(value);
    try paint.spaces(writer, constants.value_columns -| paint.columns(value));
}

const testing = std.testing;
const Histogram = @import("histogram").Histogram;

/// The latency histogram of the step below, outside any stack frame: it is 136 KiB.
threadlocal var test_latency: Histogram align(@alignOf(Histogram)) = undefined;

test "decision 34 as amended: each step writes its instant, its statuses, its causes and its own figures" {
    // A step whose figures differ from each other, so a member written from the wrong figure shows.
    const steps = [_]LadderStep{.{
        .rate = 100,
        .seconds = 4,
        .warmup_seconds = 0,
        .verdict = null,
        .requests = .{ .planned = 400, .answered = 398, .failed = 1, .refused = 1, .unanswered = 0, .queued = 3 },
        .total_ns = 4_000_000_000,
        .statuses_under_max = false,
        .latency_p50_ns = 101_000,
        .latency_p99_ns = 2_104_000,
        .latency_p99_9_ns = 50_000_000,
        .limit = .server,
        .drain_ns = 2_100_000,
        .started_unix_ns = 1_764_849_612_031_250_000,
        .statuses = &.{ .{ .status = 200, .count = 396 }, .{ .status = 503, .count = 2 } },
        .errors = &.{ .{ .name = "closed", .count = 1 }, .{ .name = "queue full", .count = 1 } },
        .send_lateness_not_queued = .{ .p50_ns = 4_000, .p99_ns = 12_000, .p99_9_ns = 31_000, .max_ns = 140_000 },
        .signals = .{
            .sent_not_queued = 395,
            .late_not_queued = 2,
            .lateness_not_queued_p99_9_ns = 31_000,
            .planned = 400,
            .queued = 3,
            .refused = 1,
            .waited_for_connection = 0,
        },
        .worker_cpu_ns = &.{ 400_000_000, 600_000_000 },
        .latency = &test_latency,
    }};
    test_latency.init();
    for (0..396) |_| test_latency.record(101_000);
    test_latency.record(2_104_000);
    test_latency.record(50_000_000);
    const ladder: Ladder = .{ .bound = null, .steps = &steps, .reported = 0, .highest_held = null, .stopped_by = null };
    var buffer: [4096]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try json(&ladder, &writer);
    const expected =
        \\"limit": "server", "drainSeconds": 0.002100000,
        \\          "started": 1764849612.031250000,
        \\          "statusCodeDistribution": { "200": 396, "503": 2 },
        \\          "errorDistribution": { "closed": 1, "queue full": 1 },
        \\          "sendLatenessNotQueuedPercentiles": { "p50": 0.000004000, "p99": 0.000012000, "p99.9": 0.000031000, "max": 0.000140000 },
        \\          "limitSignals": { "sentNotQueued": 395, "lateNotQueued": 2, "lateShare": 0.005, "lateShareMax": 0.100, "latenessMax": 0.000100000, "lateTail": false, "waited": 4, "waitedShare": 0.010, "waitedShareMax": 0.100 },
        \\          "workerCpu": [ { "seconds": 0.400000000, "share": 0.100 }, { "seconds": 0.600000000, "share": 0.150 } ],
        \\          "histograms": { "latency": [[0.000101999, 396], [0.002105999, 1], [0.050015999, 1]] } }
        \\      ]
    ;
    try testing.expect(std.mem.find(u8, writer.buffered(), expected) != null);
    // A step with no response writes a latency histogram with no counter.
    test_latency.init();
    writer = .fixed(&buffer);
    try json(&ladder, &writer);
    try testing.expect(std.mem.find(u8, writer.buffered(), ",\n          \"histograms\": { \"latency\": [] } }\n      ]") != null);
}
