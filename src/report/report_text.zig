//! The text of a run for a person (docs/design.md §11.2), and the progress line (§11.3).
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

pub fn write(result: *const Result, writer: *Writer) Writer.Error!void {
    assert(result.total_ns > 0 and result.plan_ns > 0);
    try heading(result, writer);
    try rates(result, writer);
    try ladder_part.table(result, false, writer);
    try writer.writeAll("\n  latency    ");
    try spread(result.latency, writer);
    try writer.writeAll("\n  from send  ");
    try spread(result.from_send, writer);
    try writer.writeAll("\n  lateness   ");
    try spread(result.send_lateness, writer);
    try writer.writeAll("\n  queue      ");
    try format.count(writer, result.counts.queued);
    try writer.writeAll(" requests waited");
    try queue_wait(result, writer);
    try writer.writeAll("\n\n  status     ");
    try statuses(result, writer);
    if (result.grpc) |*counted| {
        try writer.writeAll("\n  grpc       ");
        try grpc.text(counted, writer);
    }
    try writer.writeAll("\n  errors     ");
    try errors(result, writer);
    try connected(result, writer);
    try writer.writeAll("\n\n  workers    CPU ");
    for (result.worker_cpu_ns, 0..) |cpu_ns, index| {
        if (index > 0) try writer.writeAll(", ");
        try format.ratio(writer, cpu_ns, result.plan_ns, constants.per_cent, constants.per_cent_digits);
    }
    try writer.writeAll(" of the plan's time");
    if (result.environment.worker_cores) |cores| {
        try writer.writeAll(", on cores ");
        for (cores, 0..) |core, index| try writer.print("{s}{d}", .{ if (index == 0) "" else ", ", core });
    }
    try writer.writeAll("\n  limit      ");
    try limit(result, writer);
    try writer.writeAll("\n");
    if (verdict.late_tail(&result.signals)) {
        try writer.writeAll("  tail       the tool's own lateness is ");
        try format.duration(writer, result.signals.lateness_not_queued_p99_9_ns);
        try writer.writeAll(" at p99.9, so the latency past p99 holds it\n");
    }
    try machine(&result.environment, writer);
}

/// The machine and the build that made the numbers (decision 22).
fn machine(held: *const report.Environment, writer: *Writer) Writer.Error!void {
    try writer.print("\n  machine    {s}", .{if (held.system.len == 0) "unknown system" else held.system});
    if (held.cpu.len > 0) try writer.print(", {s}", .{held.cpu});
    try writer.print(", {d} cores\n", .{held.cores});
    if (!std.mem.eql(u8, held.build, release_build)) {
        try writer.print("  build      {s}: its numbers are no measurement, so build with -Drelease\n", .{held.build});
    }
}
/// The build mode whose numbers count (CLAUDE.md, Commands).
const release_build = "ReleaseSafe";

fn heading(result: *const Result, writer: *Writer) Writer.Error!void {
    try writer.print("paila {s} ({s}): {s}, ", .{ result.version, result.environment.build, result.protocol });
    try format.counted(writer, result.connections, "connection", "connections");
    if (result.streams > 1) try writer.print(" of {d} streams", .{result.streams});
    try writer.writeAll(", ");
    try format.counted(writer, result.workers, "worker", "workers");
    if (result.workers_asked) |asked| {
        if (asked != result.workers) try writer.print(" ({d} asked)", .{asked});
    }
    try writer.print(", {s}\n", .{result.backend});
    // A request that is no plain GET says what it carries (decision 24).
    if (!std.mem.eql(u8, result.method, "GET") or result.request_headers > 0 or result.body_bytes > 0) {
        try writer.print("  request    {s}, ", .{result.method});
        try format.counted(writer, result.request_headers, "header", "headers");
        try writer.writeAll(", a body of ");
        try format.counted(writer, result.body_bytes, "byte", "bytes");
        try writer.writeAll("\n");
    }
    try writer.writeAll("\n");
}

fn rates(result: *const Result, writer: *Writer) Writer.Error!void {
    const counts = &result.counts;
    try writer.writeAll("  offered    ");
    try offered(result, writer);
    try writer.print(" for {d} s: ", .{result.seconds});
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
    if (result.warmup_seconds == 0) return;
    try writer.print("  warm-up    {d} s before them: ", .{result.warmup_seconds});
    try format.count(writer, result.warmup.planned);
    try writer.writeAll(" requests, ");
    try format.count(writer, result.warmup.answered);
    try writer.writeAll(" answered, in no number below\n");
}

/// The wait of the requests that left the queue (decision 27). A request that the drain's end
/// found in the queue never left it, and has no wait to count.
fn queue_wait(result: *const Result, writer: *Writer) Writer.Error!void {
    const left = result.queue_wait.count;
    if (result.counts.queued == 0) return;
    if (left == 0) return writer.writeAll(", and none of them left the queue");
    try writer.writeAll(", p99 ");
    try format.duration(writer, result.queue_wait.percentile_ns(.p99));
    if (left == result.counts.queued) return;
    try writer.writeAll(" of the ");
    try format.count(writer, left);
    try writer.writeAll(" that left the queue");
}

/// The connections that the clients opened, the requests that waited for one to connect again
/// (decision 21), and the timeout, when the run had one (decision 26).
fn connected(result: *const Result, writer: *Writer) Writer.Error!void {
    try writer.writeAll("\n  connected  ");
    try format.count(writer, result.opened_at_start);
    try writer.writeAll(" at the start, ");
    try format.count(writer, result.opened_after_start);
    try writer.writeAll(" after it");
    if (result.signals.waited_for_connection > 0) {
        try writer.writeAll("; ");
        try format.count(writer, result.signals.waited_for_connection);
        try writer.writeAll(" requests waited for a new one");
    }
    if (result.timeout_ns) |timeout_ns| {
        try writer.writeAll("; a timeout of ");
        try format.duration(writer, timeout_ns);
        try writer.writeAll(" from each send");
    }
}

/// The rate of the plan, in the words of its pattern (decision 25).
pub fn offered(result: *const Result, writer: *Writer) Writer.Error!void {
    switch (result.pattern) {
        .even => {
            try format.count(writer, result.rate);
            try writer.writeAll(" req/s");
        },
        .bursts => |bursts| {
            try writer.writeAll("bursts of ");
            try format.count(writer, bursts.count);
            try writer.writeAll(" each ");
            try format.duration(writer, bursts.period_ns);
        },
        .ramp => |ramp| {
            try format.count(writer, ramp.start_rate);
            try writer.writeAll(" to ");
            try format.count(writer, ramp.end_rate);
            try writer.writeAll(" req/s in a line");
        },
        .random => |random| {
            try format.count(writer, result.rate);
            try writer.print(" req/s at random instants of seed {d}", .{random.seed});
        },
    }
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

/// The one line that says which side was the limit, with what the rule read (design §9,
/// decision 21).
fn limit(result: *const Result, writer: *Writer) Writer.Error!void {
    const signals = &result.signals;
    const late = verdict.late_per_mille(signals);
    switch (result.limit) {
        .tool => {
            try writer.writeAll("the tool: ");
            try share(writer, late);
            try writer.writeAll(" of its own sends left ");
            try format.duration(writer, verdict.constants.tool_lateness_ns_max);
            try writer.writeAll(" late or more, and ");
            try share(writer, verdict.constants.tool_late_per_mille_max);
            try writer.writeAll(" names the tool");
        },
        .server => {
            try writer.writeAll("the server: ");
            try share(writer, verdict.waited_per_mille(signals));
            try writer.writeAll(" of the requests waited for a stream or a connection, and ");
            try share(writer, verdict.constants.server_waited_per_mille_max);
            try writer.writeAll(" names the server (the tool: ");
            try share(writer, late);
            try writer.writeAll(" late)");
        },
        .none => {
            try writer.writeAll("none: ");
            try share(writer, verdict.waited_per_mille(signals));
            try writer.writeAll(" of the requests waited for a stream or a connection, and ");
            try share(writer, late);
            try writer.writeAll(" of the tool's own sends left late");
        },
    }
}

/// A share in parts of a thousand, as a percentage with one digit after the point.
pub fn share(writer: *Writer, per_mille: u64) Writer.Error!void {
    try writer.print("{d}.{d}%", .{ per_mille / constants.per_cent_of_per_mille, per_mille % constants.per_cent_of_per_mille });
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

/// The line of the preambles, once a second while they run (decision 32).
pub fn write_connecting(connecting: *const report.Connecting, writer: *Writer) Writer.Error!void {
    try writer.print("{d: >3} s  connecting  ", .{connecting.elapsed_s});
    try format.count(writer, connecting.ready);
    try writer.writeAll(" of ");
    try format.count(writer, connecting.connections);
    try writer.writeAll(" connections ready");
    if (connecting.failed > 0) {
        try writer.writeAll(", ");
        try format.count(writer, connecting.failed);
        try writer.writeAll(" failed");
    }
    try writer.writeAll("\n");
}
