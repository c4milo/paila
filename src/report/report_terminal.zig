//! The text of a run for a person at a terminal (docs/design.md §11.2, decision 29): each number
//! of the plain text, in color, with the percentiles in a table and the verdict's shares in bars.
//! The program chooses this form only for a terminal; a pipe gets `report_text.zig`'s.
const std = @import("std");
const assert = std.debug.assert;
const histogram = @import("histogram");
const verdict = @import("verdict");
const constants = @import("constants.zig");
const format = @import("report_format.zig");
const paint = @import("report_paint.zig");
const grpc = @import("report_grpc.zig");
const ladder_part = @import("report_ladder.zig");
const report = @import("report.zig");
const text = @import("report_text.zig");

const Writer = std.Io.Writer;
const Result = report.Result;
const Histogram = histogram.Histogram;
const Color = constants.Color;

pub fn write(result: *const Result, writer: *Writer) Writer.Error!void {
    assert(result.total_ns > 0 and result.plan_ns > 0);
    try heading(result, writer);
    try rates(result, writer);
    try ladder_part.table(result, true, writer);
    try table(result, writer);
    try waits(result, writer);
    try answers(result, writer);
    try limit(result, writer);
    try footer(result, writer);
}

/// The name in its badge, the build, the version spoken and the run's shape.
fn heading(result: *const Result, writer: *Writer) Writer.Error!void {
    try paint.badge(writer, .badge, .white, "paila");
    try writer.writeAll(" ");
    try paint.painted(writer, .dim, result.version);
    try paint.painted(writer, .dim, " · ");
    try paint.painted(writer, if (std.mem.eql(u8, result.environment.build, release_build)) .dim else .amber, result.environment.build);
    try paint.painted(writer, .dim, " · ");
    try paint.bold(writer, .violet, result.protocol);
    try color_on(writer, .dim);
    try writer.writeAll(" · ");
    try format.counted(writer, result.connections, "connection", "connections");
    if (result.streams > 1) try writer.print(" × {d} streams", .{result.streams});
    try writer.writeAll(" · ");
    try format.counted(writer, result.workers, "worker", "workers");
    if (result.workers_asked) |asked| {
        if (asked != result.workers) try writer.print(" of {d} asked", .{asked});
    }
    try writer.print(" · {s}" ++ paint.reset ++ "\n", .{result.backend});
    // A request that is no plain GET says what it carries (decision 24).
    if (!std.mem.eql(u8, result.method, "GET") or result.request_headers > 0 or result.body_bytes > 0) {
        try paint.label(writer, "request");
        try paint.bold(writer, .white, result.method);
        try color_on(writer, .dim);
        try writer.writeAll(" · ");
        try format.counted(writer, result.request_headers, "header", "headers");
        try writer.writeAll(" · a body of ");
        try format.counted(writer, result.body_bytes, "byte", "bytes");
        try writer.writeAll(paint.reset ++ "\n");
    }
    try writer.writeAll("\n");
}

/// The build mode whose numbers count (CLAUDE.md, Commands).
const release_build = "ReleaseSafe";

fn color_on(writer: *Writer, chosen: Color) Writer.Error!void {
    try paint.color(writer, chosen);
}

/// The plan's rate, the rate reached, how each planned request ended, and the warm-up.
fn rates(result: *const Result, writer: *Writer) Writer.Error!void {
    const counts = &result.counts;
    try paint.label(writer, "offered");
    try writer.writeAll("\x1b[1m");
    try text.offered(result, writer);
    try writer.writeAll(paint.reset);
    try color_on(writer, .dim);
    try writer.print(" for {d} s · ", .{result.seconds});
    try paint.counted(writer, counts.planned, " requests" ++ paint.reset ++ "\n");
    try paint.label(writer, "reached");
    try writer.writeAll("\x1b[1m");
    try paint.counted(writer, @intCast(@as(u128, result.ended()) * constants.ns_per_s / result.total_ns), " req/s" ++ paint.reset);
    const ends = [_]End{
        .{ .word = " answered", .count = counts.answered, .color = .green },
        .{ .word = " failed", .count = counts.failed, .color = .red },
        .{ .word = " refused", .count = counts.refused, .color = .amber },
        .{ .word = " unanswered", .count = counts.unanswered, .color = .amber },
    };
    for (ends) |end| {
        // A count of none is dim, so the eye goes to the ends that happened.
        try writer.writeAll("  ");
        try color_on(writer, if (end.count == 0) .dim else end.color);
        try writer.writeAll("● ");
        try paint.counted(writer, end.count, end.word);
        try writer.writeAll(paint.reset);
    }
    try writer.writeAll("\n");
    if (result.warmup_seconds > 0) {
        try paint.label(writer, "warm-up");
        try color_on(writer, .dim);
        try writer.print("{d} s before them · ", .{result.warmup_seconds});
        try paint.counted(writer, result.warmup.planned, " requests, ");
        try paint.counted(writer, result.warmup.answered, " answered, in no number below" ++ paint.reset ++ "\n");
    }
    try writer.writeAll("\n");
}

/// One way a planned request ended, its count, and its color.
const End = struct { word: []const u8, count: u64, color: Color };

/// The columns between the table's two borders: a space, the label, and four values.
const table_columns = 1 + constants.label_columns + constants.table_values * constants.value_columns;

/// The percentiles of the latency, the latency from the send and the lateness, in a box.
fn table(result: *const Result, writer: *Writer) Writer.Error!void {
    try border(writer, "╭", "╮");
    try paint.painted(writer, .faint, "  │ ");
    try paint.spaces(writer, constants.label_columns);
    try color_on(writer, .dim);
    for ([_][]const u8{ "p50", "p99", "p99.9", "max" }) |name| try padded(writer, name);
    try writer.writeAll(paint.reset);
    try paint.painted(writer, .faint, "│\n");
    try row(writer, "latency", .accent, result.latency);
    try row(writer, "from send", .cyan, result.from_send);
    try row(writer, "lateness", .violet, result.send_lateness);
    try border(writer, "╰", "╯");
}

fn border(writer: *Writer, left: []const u8, right: []const u8) Writer.Error!void {
    try color_on(writer, .faint);
    try writer.writeAll("  ");
    try writer.writeAll(left);
    for (0..table_columns) |_| try writer.writeAll("─");
    try writer.writeAll(right);
    try writer.writeAll(paint.reset ++ "\n");
}

/// `name` and the four values of `values`, or "no value" when it holds none.
fn row(writer: *Writer, name: []const u8, chosen: Color, values: *const Histogram) Writer.Error!void {
    try paint.painted(writer, .faint, "  │ ");
    try paint.painted(writer, chosen, name);
    try paint.spaces(writer, constants.label_columns - paint.columns(name));
    if (values.count == 0) {
        try paint.painted(writer, .dim, "no value");
        try paint.spaces(writer, constants.table_values * constants.value_columns - paint.columns("no value"));
    } else {
        const ns = [_]u64{ values.percentile_ns(.p50), values.percentile_ns(.p99), values.percentile_ns(.p99_9), values.max_ns };
        for (ns) |value_ns| {
            var buffer: [constants.number_bytes_max]u8 = undefined;
            try padded(writer, paint.text_of(&buffer, format.duration, value_ns));
        }
    }
    try paint.painted(writer, .faint, "│\n");
}

/// `value` and the spaces to `value_columns`.
fn padded(writer: *Writer, value: []const u8) Writer.Error!void {
    try writer.writeAll(value);
    try paint.spaces(writer, constants.value_columns -| paint.columns(value));
}

/// The queue's waits, and the connections with the requests that waited for one.
fn waits(result: *const Result, writer: *Writer) Writer.Error!void {
    try paint.label(writer, "queue");
    try paint.counted(writer, result.counts.queued, "");
    try paint.painted(writer, .dim, " requests waited");
    try queue_wait(result, writer);
    try writer.writeAll("\n");
    try paint.label(writer, "connected");
    try paint.counted(writer, result.opened_at_start, "");
    try paint.painted(writer, .dim, " at the start · ");
    try paint.counted(writer, result.opened_after_start, "");
    try paint.painted(writer, .dim, " after it");
    if (result.signals.waited_for_connection > 0) {
        try paint.painted(writer, .dim, " · ");
        try paint.counted(writer, result.signals.waited_for_connection, "");
        try paint.painted(writer, .dim, " requests waited for a new one");
    }
    if (result.timeout_ns) |timeout_ns| {
        try paint.painted(writer, .dim, " · a timeout of ");
        try format.duration(writer, timeout_ns);
        try paint.painted(writer, .dim, " from each send");
    }
    try writer.writeAll("\n");
}

/// The wait of the requests that left the queue (decision 27).
fn queue_wait(result: *const Result, writer: *Writer) Writer.Error!void {
    const left = result.queue_wait.count;
    if (result.counts.queued == 0) return;
    if (left == 0) return paint.painted(writer, .dim, ", and none of them left the queue");
    try paint.painted(writer, .dim, ", p99 ");
    try format.duration(writer, result.queue_wait.percentile_ns(.p99));
    if (left == result.counts.queued) return;
    try paint.painted(writer, .dim, " of the ");
    try paint.counted(writer, left, "");
    try paint.painted(writer, .dim, " that left the queue");
}

/// The statuses, each in the color of its class, and the errors.
fn answers(result: *const Result, writer: *Writer) Writer.Error!void {
    try paint.label(writer, "status");
    if (result.statuses.len == 0) try paint.painted(writer, .dim, "none");
    for (result.statuses, 0..) |entry, index| {
        if (index > 0) try writer.writeAll("  ");
        try color_on(writer, status_color(entry.status));
        try writer.print("{d}" ++ paint.reset ++ " ", .{entry.status});
        try format.count(writer, entry.count);
    }
    try writer.writeAll("\n");
    if (result.grpc) |*counted| try grpc.painted(counted, writer);
    try paint.label(writer, "errors");
    if (result.errors.len == 0) try paint.painted(writer, .dim, "none");
    for (result.errors, 0..) |entry, index| {
        if (index > 0) try writer.writeAll("  ");
        try paint.painted(writer, .red, entry.name);
        try writer.writeAll(" ");
        try format.count(writer, entry.count);
    }
    try writer.writeAll("\n\n");
}

fn status_color(status: u32) Color {
    return switch (status / constants.status_per_class) {
        constants.status_class_success => .green,
        constants.status_class_redirect => .cyan,
        constants.status_class_client => .amber,
        else => .red,
    };
}

/// The verdict in its badge, a bar for each of its two shares, and the tail (decision 21).
fn limit(result: *const Result, writer: *Writer) Writer.Error!void {
    const signals = &result.signals;
    const background: Color, const name: []const u8, const why: []const u8 = switch (result.limit) {
        .none => .{ .green, "LIMIT · NONE", "neither share reached its limit" },
        .server => .{ .red, "LIMIT · SERVER", "a tenth of the requests waited, and the tool sent on time" },
        .tool => .{ .violet, "LIMIT · TOOL", "a tenth of the tool's own sends left late" },
    };
    try writer.writeAll("  ");
    try paint.badge(writer, background, .ink, name);
    try writer.writeAll("  ");
    try paint.painted(writer, .dim, why);
    try writer.writeAll("\n");
    try share_line(writer, "waited", .red, verdict.waited_per_mille(signals), verdict.constants.server_waited_per_mille_max);
    try paint.counted(writer, signals.waiting(), "");
    try paint.painted(writer, .dim, " of ");
    try paint.counted(writer, signals.planned, "");
    try paint.painted(writer, .dim, " planned found no free stream or connection\n");
    try share_line(writer, "late", .violet, verdict.late_per_mille(signals), verdict.constants.tool_late_per_mille_max);
    try paint.counted(writer, signals.late_not_queued, "");
    try paint.painted(writer, .dim, " of ");
    try paint.counted(writer, signals.sent_not_queued, "");
    try paint.painted(writer, .dim, " own sends left ");
    try format.duration(writer, verdict.constants.tool_lateness_ns_max);
    try paint.painted(writer, .dim, " late or more\n");
    if (verdict.late_tail(signals)) {
        try paint.label(writer, "tail");
        try color_on(writer, .violet);
        try writer.writeAll("the tool's own lateness is ");
        try format.duration(writer, signals.lateness_not_queued_p99_9_ns);
        try writer.writeAll(" at p99.9, so the latency past p99 holds it" ++ paint.reset ++ "\n");
    }
}

/// A share's label, its bar, the share and its limit, ahead of the counts the caller writes.
fn share_line(writer: *Writer, name: []const u8, chosen: Color, per_mille: u64, limit_per_mille: u64) Writer.Error!void {
    try paint.label(writer, name);
    try paint.bar(writer, per_mille, limit_per_mille, chosen);
    try writer.writeAll("  ");
    try writer.writeAll("\x1b[1m");
    try text.share(writer, per_mille);
    try writer.writeAll(paint.reset);
    try paint.painted(writer, .dim, " of ");
    try text.share(writer, limit_per_mille);
    try paint.painted(writer, .dim, " · ");
}

/// The workers' CPU, the machine, and a build that measures nothing (decision 22).
fn footer(result: *const Result, writer: *Writer) Writer.Error!void {
    try writer.writeAll("\n");
    try paint.label(writer, "workers");
    try paint.painted(writer, .dim, "CPU ");
    for (result.worker_cpu_ns, 0..) |cpu_ns, index| {
        if (index > 0) try writer.writeAll(", ");
        try format.ratio(writer, cpu_ns, result.plan_ns, constants.per_cent, constants.per_cent_digits);
    }
    try paint.painted(writer, .dim, " of the plan's time");
    if (result.environment.worker_cores) |cores| {
        try color_on(writer, .dim);
        try writer.writeAll(", on cores ");
        for (cores, 0..) |core, index| try writer.print("{s}{d}", .{ if (index == 0) "" else ", ", core });
        try writer.writeAll(paint.reset);
    }
    try writer.writeAll("\n");
    const held = &result.environment;
    try paint.label(writer, "machine");
    try color_on(writer, .dim);
    try writer.writeAll(if (held.system.len == 0) "unknown system" else held.system);
    if (held.cpu.len > 0) try writer.print(" · {s}", .{held.cpu});
    try writer.print(" · {d} cores" ++ paint.reset ++ "\n", .{held.cores});
    if (!std.mem.eql(u8, held.build, release_build)) {
        try paint.label(writer, "build");
        try color_on(writer, .amber);
        try writer.print("{s}: its numbers are no measurement, so build with -Drelease" ++ paint.reset ++ "\n", .{held.build});
    }
}

/// The live progress line (decision 29): it erases the line, then draws a spinner, the plan's
/// seconds with a bar, and the last second's rate, answers and latency, with no newline.
pub fn write_progress_live(progress: *const report.Progress, frame: u64, plan_s: u32, writer: *Writer) Writer.Error!void {
    assert(plan_s > 0);
    try writer.writeAll(paint.erase_line);
    try paint.painted(writer, .accent, constants.spinner[frame % constants.spinner.len]);
    try writer.print(" \x1b[1m{d}" ++ paint.reset, .{@min(progress.elapsed_s, plan_s)});
    try color_on(writer, .dim);
    try writer.print("/{d} s" ++ paint.reset ++ " ", .{plan_s});
    const done = @min(constants.live_bar_cells, @as(u64, progress.elapsed_s) * constants.live_bar_cells / plan_s);
    try paint.run(writer, .accent, "━", done);
    try paint.run(writer, .faint, "─", constants.live_bar_cells - done);
    // Past the plan, the run waits for the requests still in flight (decision 32).
    if (progress.elapsed_s > plan_s) return drained(progress, writer);
    try writer.writeAll("  \x1b[1m");
    try paint.counted(writer, progress.rate, paint.reset);
    try paint.painted(writer, .dim, " req/s · ");
    try paint.counted(writer, progress.answered, "");
    try paint.painted(writer, .dim, " answered");
    const under_ns = progress.latency_under_ns orelse return;
    try paint.painted(writer, .dim, " · p99 < ");
    try format.duration(writer, under_ns);
}

/// The live line while the preambles run (decision 32): a spinner, the connections whose
/// preamble got a response and those whose preamble failed, and the seconds since the start,
/// with no newline.
pub fn write_connecting_live(connecting: *const report.Connecting, frame: u64, writer: *Writer) Writer.Error!void {
    try writer.writeAll(paint.erase_line);
    try paint.painted(writer, .accent, constants.spinner[frame % constants.spinner.len]);
    try writer.writeAll(" \x1b[1mconnecting" ++ paint.reset ++ "  \x1b[1m");
    try paint.counted(writer, connecting.ready, paint.reset);
    try color_on(writer, .dim);
    try writer.writeAll(" of ");
    try format.count(writer, connecting.connections);
    try writer.writeAll(" connections ready" ++ paint.reset);
    if (connecting.failed > 0) {
        try paint.painted(writer, .dim, " · ");
        try color_on(writer, .red);
        try paint.counted(writer, connecting.failed, " failed" ++ paint.reset);
    }
    try color_on(writer, .dim);
    try writer.print(" · {d} s" ++ paint.reset, .{connecting.elapsed_s});
}

/// The live line's end after the plan: the answers, and the wait for the last responses.
fn drained(progress: *const report.Progress, writer: *Writer) Writer.Error!void {
    try writer.writeAll("  \x1b[1m");
    try paint.counted(writer, progress.answered, "");
    try paint.painted(writer, .dim, " answered · waiting for the last responses");
}

/// Erases the live line once the run ends, so the report starts on a clean line.
pub fn erase_progress_live(writer: *Writer) Writer.Error!void {
    try writer.writeAll(paint.erase_line);
}
