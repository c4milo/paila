//! The progress lines of a run (docs/design.md §11.3, decision 17). The main thread loads each
//! worker's counters once a second and prints the differences. The workers run no code for it.
const std = @import("std");
const report = @import("report");
const worker_module = @import("worker");
const constants = @import("constants.zig");
const system_clock = @import("system_clock.zig");

const Local = worker_module.Counters.Local;

/// Prints one line a second to stderr until each worker has ended.
pub fn watch(comptime Worker: type, context: anytype, workers: []const *Worker) void {
    var previous: Local = .{};
    for (1..constants.progress_lines_max) |second| {
        if (!sleep_a_period(Worker, context.io, workers)) return;
        const now = total(Worker, workers);
        report.write_progress(&line(@intCast(second), &previous, &now), context.err) catch {};
        context.err.flush() catch {};
        previous = now;
    }
}

/// Sleeps one period in short steps. False when each worker ended before the period did.
fn sleep_a_period(comptime Worker: type, io: std.Io, workers: []const *Worker) bool {
    for (0..constants.progress_period_ms / constants.progress_step_ms) |_| {
        system_clock.sleep_ms(io, constants.progress_step_ms);
        var running = false;
        for (workers) |made| running = running or !made.done.load(.acquire);
        if (!running) return false;
    }
    return true;
}

/// The counters of each worker, added.
fn total(comptime Worker: type, workers: []const *Worker) Local {
    var sum: Local = .{};
    for (workers) |made| {
        const loaded = made.counters.load();
        sum.planned += loaded.planned;
        sum.sent += loaded.sent;
        sum.answered += loaded.answered;
        sum.lateness_sum_ns += loaded.lateness_sum_ns;
        for (&sum.lateness_decades, loaded.lateness_decades) |*decade, count| decade.* += count;
    }
    return sum;
}

/// The line of one second: the totals, and what the second itself sent.
pub fn line(second: u32, previous: *const Local, now: *const Local) report.Progress {
    const sent = now.sent - previous.sent;
    var decades = now.lateness_decades;
    for (&decades, previous.lateness_decades) |*decade, before| decade.* -= before;
    return .{
        .elapsed_s = second,
        .sent = now.sent,
        .answered = now.answered,
        .rate = sent,
        .lateness_mean_ns = if (sent == 0) 0 else (now.lateness_sum_ns - previous.lateness_sum_ns) / sent,
        .lateness_under_ns = worker_module.bound_of_most(&decades),
    };
}

test "design §11.3: a line gives the totals, and the rate and the lateness of its own second" {
    var previous: Local = .{};
    previous.sent = 100;
    previous.answered = 90;
    previous.lateness_sum_ns = 400_000;
    previous.lateness_decades[1] = 100;
    var now: Local = previous;
    now.sent = 350;
    now.answered = 340;
    now.lateness_sum_ns = 400_000 + 250 * 20_000;
    now.lateness_decades[1] = 100;
    now.lateness_decades[2] = 250;
    const made = line(7, &previous, &now);
    try std.testing.expectEqual(7, made.elapsed_s);
    try std.testing.expectEqual(350, made.sent);
    try std.testing.expectEqual(340, made.answered);
    try std.testing.expectEqual(250, made.rate);
    try std.testing.expectEqual(20_000, made.lateness_mean_ns);
    // Each request of this second left in the decade under 100 µs: the first second's do not count.
    try std.testing.expectEqual(100_000, made.lateness_under_ns.?);
    const idle = line(8, &now, &now);
    try std.testing.expectEqual(0, idle.rate);
    try std.testing.expectEqual(0, idle.lateness_mean_ns);
    try std.testing.expectEqual(null, idle.lateness_under_ns);
}
