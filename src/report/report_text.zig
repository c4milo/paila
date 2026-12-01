//! The text of a run for a person (docs/design.md §11.2), and the progress line (§11.3).
const std = @import("std");
const assert = std.debug.assert;
const histogram = @import("histogram");
const constants = @import("constants.zig");
const format = @import("report_format.zig");
const report = @import("report.zig");

const Writer = std.Io.Writer;
const Result = report.Result;
const Histogram = histogram.Histogram;

pub fn write(result: *const Result, writer: *Writer) Writer.Error!void {
    assert(result.total_ns > 0 and result.plan_ns > 0);
    try heading(result, writer);
    try rates(result, writer);
    try writer.writeAll("\n  latency    ");
    try spread(result.latency, writer);
    try writer.writeAll("\n  from send  ");
    try spread(result.from_send, writer);
    try writer.writeAll("\n  lateness   ");
    try spread(result.send_lateness, writer);
    try writer.writeAll("\n  queue      ");
    try format.count(writer, result.counts.queued);
    try writer.writeAll(" requests waited");
    if (result.counts.queued > 0) {
        try writer.writeAll(", p99 ");
        try format.duration(writer, result.queue_wait.percentile_ns(.p99));
    }
    try writer.writeAll("\n\n  status     ");
    try statuses(result, writer);
    try writer.writeAll("\n  errors     ");
    try errors(result, writer);
    try writer.writeAll("\n\n  workers    CPU ");
    for (result.worker_cpu_ns, 0..) |cpu_ns, index| {
        if (index > 0) try writer.writeAll(", ");
        try format.ratio(writer, cpu_ns, result.plan_ns, constants.per_cent, constants.per_cent_digits);
    }
    try writer.writeAll(" of the plan's time\n  limit      ");
    try limit(result, writer);
    try writer.writeAll("\n");
}

fn heading(result: *const Result, writer: *Writer) Writer.Error!void {
    try writer.print("paila {s}: {s}, {d} connections", .{ result.version, result.protocol, result.connections });
    if (result.streams > 1) try writer.print(" of {d} streams", .{result.streams});
    try writer.print(", {d} workers", .{result.workers});
    if (result.workers_asked) |asked| {
        if (asked != result.workers) try writer.print(" ({d} asked)", .{asked});
    }
    try writer.print(", {s}\n\n", .{result.backend});
}

fn rates(result: *const Result, writer: *Writer) Writer.Error!void {
    const counts = &result.counts;
    try writer.writeAll("  offered    ");
    try format.count(writer, result.rate);
    try writer.print(" req/s for {d} s: ", .{result.seconds});
    try format.count(writer, counts.planned);
    try writer.writeAll(" requests\n  reached    ");
    try format.count(writer, @intCast(@as(u128, result.ended()) * constants.ns_per_s / result.total_ns));
    try writer.writeAll(" req/s: ");
    inline for (.{ "answered", "failed", "refused", "unanswered" }, 0..) |name, index| {
        if (index > 0) try writer.writeAll(", ");
        try format.count(writer, @field(counts, name));
        try writer.writeAll(" " ++ name);
    }
    try writer.writeAll("\n");
}

/// The percentiles and the greatest value of one histogram, on one line.
fn spread(values: *const Histogram, writer: *Writer) Writer.Error!void {
    if (values.count == 0) return writer.writeAll("no value");
    inline for (.{ .{ "p50 ", .p50 }, .{ "   p99 ", .p99 }, .{ "   p99.9 ", .p99_9 } }) |entry| {
        try writer.writeAll(entry[0]);
        try format.duration(writer, values.percentile_ns(entry[1]));
    }
    try writer.writeAll("   max ");
    try format.duration(writer, values.max_ns);
}

fn statuses(result: *const Result, writer: *Writer) Writer.Error!void {
    if (result.statuses.len == 0) return writer.writeAll("none");
    for (result.statuses, 0..) |entry, index| {
        try writer.print("{s}{d}: ", .{ if (index == 0) "" else ", ", entry.status });
        try format.count(writer, entry.count);
    }
}

fn errors(result: *const Result, writer: *Writer) Writer.Error!void {
    if (result.errors.len == 0) return writer.writeAll("none");
    for (result.errors, 0..) |entry, index| {
        try writer.print("{s}{s}: ", .{ if (index == 0) "" else ", ", entry.name });
        try format.count(writer, entry.count);
    }
}

/// The one line that says which side was the limit (design §9).
fn limit(result: *const Result, writer: *Writer) Writer.Error!void {
    switch (result.limit) {
        .tool => try writer.writeAll("the tool: it sent late, or a worker had no idle time"),
        .server => try writer.writeAll("the server: the window was full while the tool had idle time"),
        .none => try writer.writeAll("none: each request left on time, and none waited"),
    }
}

/// One line for one second of a run: `  3 s  sent 119,987  answered 119,952  39,996 req/s ...`.
pub fn write_progress(progress: *const report.Progress, writer: *Writer) Writer.Error!void {
    try writer.print("{d: >3} s  sent ", .{progress.elapsed_s});
    try format.count(writer, progress.sent);
    try writer.writeAll("  answered ");
    try format.count(writer, progress.answered);
    try writer.writeAll("  ");
    try format.count(writer, progress.rate);
    try writer.writeAll(" req/s  lateness mean ");
    try format.duration(writer, progress.lateness_mean_ns);
    if (progress.lateness_under_ns) |under_ns| {
        try writer.writeAll(", 99.9% under ");
        try format.duration(writer, under_ns);
    }
    try writer.writeAll("\n");
}
