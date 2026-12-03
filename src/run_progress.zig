//! The progress lines of a run (docs/design.md §11.3, decision 17). The main thread loads each
//! worker's counters once a second and prints the differences. The workers run no code for it.
const std = @import("std");
const report = @import("report");
const worker_module = @import("worker");
const constants = @import("constants.zig");
const system_clock = @import("system_clock.zig");

const Local = worker_module.Counters.Local;

/// Prints one line a second to stderr until each worker has ended, or in a terminal redraws one
/// line in place (decisions 29 and 32). `plan_s` counts the warm-up's seconds and the plan's of
/// each step. `waiter.wait()` sleeps one short step, and starts each step of a ladder as the last
/// one ends (decision 34).
pub fn watch(comptime Worker: type, context: anytype, workers: []const *Worker, plan_s: u32, waiter: anytype) void {
    if (context.forms.progress == .live) return watch_live(Worker, context, workers, plan_s, waiter);
    var previous: Local = .{};
    for (1..constants.progress_lines_max) |second| {
        if (!sleep_steps(Worker, waiter, workers, period_steps)) return;
        const now = total(Worker, workers);
        report.write_progress(&line(@intCast(second), &previous, &now), context.err) catch {};
        context.err.flush() catch {};
        previous = now;
    }
}

/// The live line: a redraw each `live_redraw_ms`, with the totals of the last whole second. The
/// line is erased when each worker has ended, so the report starts on a clean line.
fn watch_live(comptime Worker: type, context: anytype, workers: []const *Worker, plan_s: u32, waiter: anytype) void {
    var previous: Local = .{};
    var shown = line(0, &previous, &previous);
    var frame: u64 = 0;
    defer {
        report.erase_progress_live(context.err) catch {};
        context.err.flush() catch {};
    }
    for (1..constants.progress_lines_max) |second| {
        for (0..constants.progress_period_ms / constants.live_redraw_ms) |_| {
            if (!sleep_steps(Worker, waiter, workers, redraw_steps)) return;
            frame += 1;
            report.write_progress_live(&shown, frame, plan_s, context.err) catch {};
            context.err.flush() catch {};
        }
        const now = total(Worker, workers);
        shown = line(@intCast(second), &previous, &now);
        previous = now;
    }
}

/// What the progress shows while the preambles run (decision 32). The main thread calls `show`
/// after each look at the workers. It draws the live line each `live_redraw_ms`, or one line each
/// second, so a run whose connections are slow to answer shows them.
pub const Connecting = struct {
    start_ms: u64,
    /// The periods drawn so far.
    drawn: u64 = 0,

    pub fn init(io: std.Io) Connecting {
        return .{ .start_ms = system_clock.awake_ms(io) };
    }

    pub fn show(state: *Connecting, comptime Worker: type, context: anytype, workers: []const *Worker, connections: u64) void {
        if (context.forms.progress == .none) return;
        const live = context.forms.progress == .live;
        const period_ms = if (live) constants.live_redraw_ms else constants.progress_period_ms;
        const waited_ms = system_clock.awake_ms(context.io) - state.start_ms;
        if (waited_ms < (state.drawn + 1) * period_ms) return;
        state.drawn = waited_ms / period_ms;
        const shown = connecting_of(Worker, workers, connections, waited_ms);
        if (live) {
            report.write_connecting_live(&shown, state.drawn, context.err) catch {};
        } else {
            report.write_connecting(&shown, context.err) catch {};
        }
        context.err.flush() catch {};
    }

    /// Erases the live line, so the plan's line or a message starts on a clean line.
    pub fn end(state: *const Connecting, context: anytype) void {
        if (state.drawn == 0 or context.forms.progress != .live) return;
        report.erase_progress_live(context.err) catch {};
        context.err.flush() catch {};
    }
};

/// The connections whose preamble each worker saw end, added.
fn connecting_of(comptime Worker: type, workers: []const *Worker, connections: u64, waited_ms: u64) report.Connecting {
    var shown: report.Connecting = .{ .elapsed_s = @intCast(waited_ms / constants.ms_per_s), .connections = connections, .ready = 0, .failed = 0 };
    for (workers) |made| {
        const loaded = made.counters.load();
        shown.ready += loaded.preambles_ready;
        shown.failed += loaded.preambles_failed;
    }
    return shown;
}

/// The steps of one period, and of one redraw of the live line.
const period_steps = constants.progress_period_ms / constants.progress_step_ms;
const redraw_steps = constants.live_redraw_ms / constants.progress_step_ms;

/// Sleeps `steps` short steps. False when each worker ended before they did.
fn sleep_steps(comptime Worker: type, waiter: anytype, workers: []const *Worker, steps: u64) bool {
    for (0..steps) |_| {
        waiter.wait();
        if (ended(Worker, workers)) return false;
    }
    return true;
}

/// Whether each worker's thread has ended.
pub fn ended(comptime Worker: type, workers: []const *Worker) bool {
    for (workers) |made| {
        if (!made.done.load(.acquire)) return false;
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
        for (&sum.latency_decades, loaded.latency_decades) |*decade, count| decade.* += count;
    }
    return sum;
}

/// The line of one second: the totals, and what the second itself sent.
pub fn line(second: u32, previous: *const Local, now: *const Local) report.Progress {
    const sent = now.sent - previous.sent;
    var decades = now.lateness_decades;
    for (&decades, previous.lateness_decades) |*decade, before| decade.* -= before;
    var latencies = now.latency_decades;
    for (&latencies, previous.latency_decades) |*decade, before| decade.* -= before;
    return .{
        .elapsed_s = second,
        .sent = now.sent,
        .answered = now.answered,
        .rate = sent,
        .lateness_mean_ns = if (sent == 0) 0 else (now.lateness_sum_ns - previous.lateness_sum_ns) / sent,
        .lateness_under_ns = worker_module.bound_of_most(&decades, worker_module.lateness_one_in),
        .latency_under_ns = worker_module.bound_of_most(&latencies, worker_module.latency_one_in),
    };
}

test "design §11.3: a line gives the totals, and the rate and the lateness of its own second" {
    var previous: Local = .{};
    previous.sent = 100;
    previous.answered = 90;
    previous.lateness_sum_ns = 400_000;
    previous.lateness_decades[1] = 100;
    previous.latency_decades[5] = 90;
    var now: Local = previous;
    now.sent = 350;
    now.answered = 340;
    now.lateness_sum_ns = 400_000 + 250 * 20_000;
    now.lateness_decades[1] = 100;
    now.lateness_decades[2] = 250;
    now.latency_decades[3] = 250;
    const made = line(7, &previous, &now);
    try std.testing.expectEqual(7, made.elapsed_s);
    try std.testing.expectEqual(350, made.sent);
    try std.testing.expectEqual(340, made.answered);
    try std.testing.expectEqual(250, made.rate);
    try std.testing.expectEqual(20_000, made.lateness_mean_ns);
    // Each request of this second left in the decade under 100 µs: the first second's do not count.
    try std.testing.expectEqual(100_000, made.lateness_under_ns.?);
    // Each response of this second ended under 1 ms, whatever the first second's did.
    try std.testing.expectEqual(1_000_000, made.latency_under_ns.?);
    const idle = line(8, &now, &now);
    try std.testing.expectEqual(0, idle.rate);
    try std.testing.expectEqual(0, idle.lateness_mean_ns);
    try std.testing.expectEqual(null, idle.lateness_under_ns);
    try std.testing.expectEqual(null, idle.latency_under_ns);
}
