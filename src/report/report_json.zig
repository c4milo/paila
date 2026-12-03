//! The JSON of a run (docs/design.md §11.1). `summary`, `latencyPercentiles`,
//! `statusCodeDistribution` and `errorDistribution` have oha's names and units, and each time is
//! in seconds. `paila` holds the tool's own figures (decision 15).
const std = @import("std");
const assert = std.debug.assert;
const histogram = @import("histogram");
const constants = @import("constants.zig");
const format = @import("report_format.zig");
const grpc = @import("report_grpc.zig");
const ladder_part = @import("report_ladder.zig");
const report = @import("report.zig");
const verdict = @import("verdict");

const Writer = std.Io.Writer;
const Result = report.Result;
const Histogram = histogram.Histogram;
const Quantile = histogram.Quantile;

pub fn write(result: *const Result, writer: *Writer) Writer.Error!void {
    assert(result.total_ns > 0 and result.plan_ns > 0);
    try writer.writeAll("{\n");
    try summary(result, writer);
    try writer.writeAll("  \"latencyPercentiles\": {");
    try percentiles(result.latency, writer, &oha_quantiles);
    try writer.writeAll(" },\n");
    try statuses(result, writer);
    try errors(result, writer);
    try own(result, writer);
    try writer.writeAll("}\n");
}

/// The percentiles oha writes, by the names it writes them under.
const oha_quantiles = [_]struct { []const u8, Quantile }{
    .{ "p10", .p10 }, .{ "p25", .p25 }, .{ "p50", .p50 },     .{ "p75", .p75 },       .{ "p90", .p90 },
    .{ "p95", .p95 }, .{ "p99", .p99 }, .{ "p99.9", .p99_9 }, .{ "p99.99", .p99_99 },
};

/// The percentiles of the tool's own histograms.
const own_quantiles = [_]struct { []const u8, Quantile }{
    .{ "p50", .p50 }, .{ "p99", .p99 }, .{ "p99.9", .p99_9 },
};

fn summary(result: *const Result, writer: *Writer) Writer.Error!void {
    const counts = &result.counts;
    try writer.writeAll("  \"summary\": {\n    \"successRate\": ");
    // A rate of exactly 1 is written as `1.0`, which the report compares with 1.0.
    if (counts.planned > 0 and counts.answered == counts.planned) {
        try writer.writeAll("1.0");
    } else if (counts.planned == 0) {
        try writer.writeAll("0.0");
    } else {
        try format.ratio(writer, counts.answered, counts.planned, constants.parts_per_million, constants.parts_per_million_digits);
    }
    try writer.writeAll(",\n    \"total\": ");
    try format.seconds(writer, result.total_ns);
    try writer.writeAll(",\n    \"slowest\": ");
    try format.seconds(writer, result.latency.max_ns);
    try writer.writeAll(",\n    \"fastest\": ");
    try format.seconds(writer, if (result.latency.count == 0) 0 else result.latency.min_ns);
    try writer.writeAll(",\n    \"average\": ");
    try format.seconds(writer, result.latency.mean_ns());
    try writer.writeAll(",\n    \"requestsPerSec\": ");
    // The requests that ended in a second of `total`, with three digits after the point.
    const scaled: u128 = @as(u128, result.ended()) * constants.ns_per_s * constants.per_mille / result.total_ns;
    try writer.print("{d}.{d:0>3}", .{ scaled / constants.per_mille, scaled % constants.per_mille });
    try writer.writeAll("\n  },\n");
}

fn percentiles(values: *const Histogram, writer: *Writer, quantiles: []const struct { []const u8, Quantile }) Writer.Error!void {
    for (quantiles, 0..) |entry, index| {
        try writer.print("{s} \"{s}\": ", .{ if (index == 0) "" else ",", entry[0] });
        try format.seconds(writer, values.percentile_ns(entry[1]));
    }
}

fn statuses(result: *const Result, writer: *Writer) Writer.Error!void {
    try writer.writeAll("  \"statusCodeDistribution\": {");
    for (result.statuses, 0..) |entry, index| {
        try writer.print("{s} \"{d}\": {d}", .{ if (index == 0) "" else ",", entry.status, entry.count });
    }
    try writer.writeAll(if (result.statuses.len == 0) "},\n" else " },\n");
}

fn errors(result: *const Result, writer: *Writer) Writer.Error!void {
    try writer.writeAll("  \"errorDistribution\": {");
    for (result.errors, 0..) |entry, index| {
        // A cause is one of the tool's own names: letters, digits and spaces, with no quote.
        for (entry.name) |byte| assert(byte != '"' and byte != '\\' and byte >= ' ');
        try writer.print("{s} \"{s}\": {d}", .{ if (index == 0) "" else ",", entry.name, entry.count });
    }
    try writer.writeAll(if (result.errors.len == 0) "},\n" else " },\n");
}

fn own(result: *const Result, writer: *Writer) Writer.Error!void {
    try writer.print("  \"paila\": {{\n    \"version\": \"{s}\",\n    \"colibri\": \"{s}\",\n", .{ result.version, result.colibri_version });
    try writer.print("    \"backend\": \"{s}\",\n    \"protocol\": \"{s}\",\n", .{ result.backend, result.protocol });
    try writer.print("    \"rate\": {d},\n    \"seconds\": {d},\n", .{ result.rate, result.seconds });
    try writer.print("    \"connections\": {d},\n    \"streams\": {d},\n", .{ result.connections, result.streams });
    try pattern(result, writer);
    try ladder_part.json(if (result.ladder) |*ladder| ladder else null, writer);
    try writer.writeAll("    \"timeout\": ");
    if (result.timeout_ns) |timeout_ns| try format.seconds(writer, timeout_ns) else try writer.writeAll("null");
    try writer.print(",\n    \"connectionsOpened\": {{ \"atStart\": {d}, \"afterStart\": {d} }},\n", .{ result.opened_at_start, result.opened_after_start });
    try writer.writeAll("    \"method\": ");
    try format.json_string(writer, result.method);
    try writer.print(",\n    \"headers\": {d},\n    \"bodyBytes\": {d},\n", .{ result.request_headers, result.body_bytes });
    if (result.workers_asked) |asked| {
        try writer.print("    \"workersAsked\": {d},\n", .{asked});
    } else try writer.writeAll("    \"workersAsked\": null,\n");
    try writer.print("    \"workers\": {d},\n", .{result.workers});
    const counts = &result.counts;
    try writer.print("    \"requests\": {{ \"planned\": {d}, \"sent\": {d}, \"answered\": {d}, \"failed\": {d}, \"refused\": {d}, \"unanswered\": {d}, \"queued\": {d} }},\n", .{
        counts.planned, counts.sent, counts.answered, counts.failed, counts.refused, counts.unanswered, counts.queued,
    });
    try grpc.json(if (result.grpc) |*counted| counted else null, writer);
    try lateness(result, writer);
    const warmup = &result.warmup;
    try writer.print("    \"warmup\": {{ \"seconds\": {d}, \"requests\": {{ \"planned\": {d}, \"answered\": {d}, \"failed\": {d}, \"refused\": {d}, \"unanswered\": {d} }} }},\n", .{
        result.warmup_seconds, warmup.planned, warmup.answered, warmup.failed, warmup.refused, warmup.unanswered,
    });
    try writer.print("    \"preamble\": {{ \"requests\": {d}, \"seconds\": ", .{result.preamble_requests});
    try format.seconds(writer, result.preamble_ns);
    try writer.writeAll(" },\n    \"workerCpu\": [");
    for (result.worker_cpu_ns, 0..) |cpu_ns, index| {
        try writer.writeAll(if (index == 0) " { \"seconds\": " else ", { \"seconds\": ");
        try format.seconds(writer, cpu_ns);
        try writer.writeAll(", \"share\": ");
        try format.ratio(writer, cpu_ns, result.plan_ns, constants.per_mille, constants.per_mille_digits);
        try writer.writeAll(" }");
    }
    try writer.print(" ],\n    \"limit\": \"{s}\",\n", .{result.limit.text()});
    try limit_signals(result, writer);
    try environment(&result.environment, writer);
    try per_second(result, writer);
    try histograms(result, writer);
    try writer.writeAll("  }\n");
}

/// One row for each second of the plan, by the second its requests were planned in (decision
/// 23), and by its step of a ladder (decision 34). `latencyMean` is of the answered requests, and
/// 0 with none.
fn per_second(result: *const Result, writer: *Writer) Writer.Error!void {
    try writer.writeAll("    \"perSecond\": [");
    var rows: ladder_part.Rows = .init(result);
    for (result.per_second, 0..) |*row, index| {
        const place = rows.place(index);
        try writer.print("{s}\n      {{ \"step\": {d}, \"second\": {d}, \"warmup\": {}, ", .{ if (index == 0) "" else ",", place.step, place.second, place.warmup });
        try writer.print("\"planned\": {d}, \"answered\": {d}, \"failed\": {d}, \"refused\": {d}, \"unanswered\": {d}, \"queued\": {d}, \"latencyMean\": ", .{
            row.planned, row.answered, row.failed, row.refused, row.unanswered, row.queued,
        });
        try format.seconds(writer, if (row.answered == 0) 0 else row.latency_sum_ns / row.answered);
        try writer.writeAll(", \"latencyMax\": ");
        try format.seconds(writer, row.latency_max_ns);
        try writer.writeAll(", \"latenessMax\": ");
        try format.seconds(writer, row.lateness_max_ns);
        try writer.writeAll(" }");
    }
    try writer.writeAll("\n    ],\n");
}

/// Each counter that holds a value, as its upper bound in seconds and its count (decision 23).
/// The counters are the histogram's fixed ones, so two runs add up entry by entry.
fn histograms(result: *const Result, writer: *Writer) Writer.Error!void {
    const named = [_]struct { []const u8, *const Histogram }{
        .{ "latency", result.latency },
        .{ "fromSend", result.from_send },
        .{ "sendLatenessNotQueued", result.send_lateness_not_queued },
    };
    try writer.writeAll("    \"histograms\": {");
    for (named, 0..) |entry, index| {
        try writer.print("{s}\n      \"{s}\": [", .{ if (index == 0) "" else ",", entry[0] });
        try counters(entry[1], writer);
        try writer.writeAll("]");
    }
    try writer.writeAll("\n    }\n");
}

fn counters(values: *const Histogram, writer: *Writer) Writer.Error!void {
    var first = true;
    for (&values.counts, 0..) |count, counter| {
        if (count == 0) continue;
        try writer.writeAll(if (first) "[" else ", [");
        first = false;
        try format.seconds(writer, histogram.upper_bound_ns(@intCast(counter)));
        try writer.print(", {d}]", .{count});
    }
}

/// Where the planned instants were (decision 25): the pattern's name, and what sets it.
fn pattern(result: *const Result, writer: *Writer) Writer.Error!void {
    try writer.print("    \"pattern\": {{ \"name\": \"{s}\"", .{@tagName(result.pattern)});
    switch (result.pattern) {
        .even => {},
        .bursts => |bursts| {
            try writer.print(", \"burstRequests\": {d}, \"burstPeriod\": ", .{bursts.count});
            try format.seconds(writer, bursts.period_ns);
        },
        .ramp => |ramp| try writer.print(", \"rateStart\": {d}, \"rateEnd\": {d}", .{ ramp.start_rate, ramp.end_rate }),
        .random => |random| try writer.print(", \"seed\": {d}", .{random.seed}),
    }
    try writer.writeAll(" },\n");
}

/// What the verdict read (design §9, decision 21): the sends of the tool's own, the late ones,
/// their share and its limit, and the lateness that counts as late.
fn limit_signals(result: *const Result, writer: *Writer) Writer.Error!void {
    const signals = &result.signals;
    try writer.print("    \"limitSignals\": {{ \"sentNotQueued\": {d}, \"lateNotQueued\": {d}, \"lateShare\": ", .{ signals.sent_not_queued, signals.late_not_queued });
    try format.ratio(writer, signals.late_not_queued, @max(signals.sent_not_queued, 1), constants.per_mille, constants.per_mille_digits);
    try writer.writeAll(", \"lateShareMax\": ");
    try format.ratio(writer, verdict.constants.tool_late_per_mille_max, verdict.constants.per_mille, constants.per_mille, constants.per_mille_digits);
    try writer.writeAll(", \"latenessMax\": ");
    try format.seconds(writer, verdict.constants.tool_lateness_ns_max);
    try writer.print(", \"lateTail\": {}, \"waited\": {d}, \"waitedShare\": ", .{ verdict.late_tail(signals), signals.waiting() });
    try format.ratio(writer, signals.waiting(), @max(signals.planned, 1), constants.per_mille, constants.per_mille_digits);
    try writer.writeAll(", \"waitedShareMax\": ");
    try format.ratio(writer, verdict.constants.server_waited_per_mille_max, verdict.constants.per_mille, constants.per_mille, constants.per_mille_digits);
    try writer.writeAll(" },\n");
}

/// How the number was made (decision 22).
fn environment(held: *const report.Environment, writer: *Writer) Writer.Error!void {
    try writer.writeAll("    \"environment\": {\n      \"build\": ");
    try format.json_string(writer, held.build);
    try writer.writeAll(",\n      \"arguments\": [");
    for (held.arguments, 0..) |argument, index| {
        if (index > 0) try writer.writeAll(", ");
        try format.json_string(writer, argument);
    }
    try writer.print("],\n      \"started\": {d},\n      \"system\": ", .{held.started_unix_s});
    try format.json_string(writer, held.system);
    try writer.writeAll(",\n      \"cpu\": ");
    try format.json_string(writer, held.cpu);
    try writer.print(",\n      \"cores\": {d},\n      \"workerCores\": ", .{held.cores});
    if (held.worker_cores) |cores| {
        try writer.writeAll("[");
        for (cores, 0..) |core, index| try writer.print("{s}{d}", .{ if (index == 0) "" else ", ", core });
        try writer.writeAll("]\n    },\n");
    } else try writer.writeAll("null\n    },\n");
}

/// The tool's four histograms of its own, each with its percentiles and its greatest value.
fn lateness(result: *const Result, writer: *Writer) Writer.Error!void {
    const named = [_]struct { []const u8, *const Histogram }{
        .{ "fromSendPercentiles", result.from_send },
        .{ "sendLatenessPercentiles", result.send_lateness },
        .{ "sendLatenessNotQueuedPercentiles", result.send_lateness_not_queued },
        .{ "queueWaitPercentiles", result.queue_wait },
    };
    for (named) |entry| {
        try writer.print("    \"{s}\": {{", .{entry[0]});
        try percentiles(entry[1], writer, &own_quantiles);
        try writer.writeAll(", \"max\": ");
        try format.seconds(writer, entry[1].max_ns);
        try writer.writeAll(" },\n");
    }
}
