//! The cycle of a worker's loop (docs/design.md §7). Each function takes the worker
//! (`worker.zig`).
const std = @import("std");
const assert = std.debug.assert;
const stdx = @import("stdx");
const constants = @import("constants.zig");
const adapter = @import("worker_adapter.zig");
const cpu_time = @import("cpu_time.zig");
const datagram = @import("worker_datagram.zig");
const exchange = @import("worker_exchange.zig");
const loop_clock = @import("loop_clock.zig");
const placement = @import("placement.zig");
const phase = @import("worker_phase.zig");

/// The worker's thread: the preamble, the plan, the drain and the stop.
pub fn run(worker: anytype) void {
    run_loop(worker) catch |failure| {
        worker.failure = failure;
    };
    // A worker that failed before its preamble ended still lets the plan start.
    if (worker.ready_ns.load(.acquire) == 0) worker.ready_ns.store(1, .release);
    worker.done.store(true, .release);
}

fn run_loop(worker: anytype) !void {
    const Worker = @TypeOf(worker.*);
    if (worker.options.core) |core| try placement.pin(core);
    cpu_time.set_timer_slack();
    _ = stdx.platform.set_data_independent_timing(worker.options.cpu_features, true);
    const options = Worker.loop_options(@intCast(worker.memory.connections.len));
    try worker.loop.init(worker.memory.loop, &options);
    if (comptime Worker.speaks_quic) try datagram.start(worker);
    // The first tick reads the clock, which is 0 until then.
    _ = try worker.loop.tick(worker.memory.events, 0);
    worker.now_ns = worker.loop.now_ns();
    worker.end_ns = worker.now_ns;
    try phase.open(worker);
    for (0..constants.cycles_max) |_| {
        if (worker.phase == .done) return;
        try cycle(worker);
    }
    unreachable;
}

/// One cycle: the tick, the clock, the send instants, the completions, the phase's own step, and
/// the turns.
fn cycle(worker: anytype) !void {
    const count = try worker.loop.tick(worker.memory.events, wait_ns(worker));
    worker.submitted = false;
    const now_ns = worker.loop.now_ns();
    assert(now_ns >= worker.now_ns);
    worker.now_ns = now_ns;
    worker.end_ns = end_ns(count, now_ns, loop_clock);
    exchange.stamp_sends(worker);
    for (worker.memory.events[0..count]) |event| adapter.complete(worker, event);
    phase.step(worker);
    turn_connections(worker);
    worker.counters.publish(&worker.local);
}

/// The end of each response that a cycle completes. A tick that did not wait reads the clock at
/// its start, before the system call that hands the kernel its sends and returns its events, so
/// a response that call returns ends after that reading. So the end is `clock` read again after
/// a tick that returned events. A tick with none keeps `tick_ns`, which is after the bytes of a
/// response that an earlier tick returned (decision 36). The send instant stays `tick_ns`.
pub fn end_ns(count: u32, tick_ns: u64, clock: anytype) u64 {
    if (count == 0) return tick_ns;
    const read_ns = clock.now_ns();
    assert(read_ns >= tick_ns);
    return read_ns;
}

/// How long the next tick waits. A tick with an operation to submit does not block, so the
/// clock's reading after it is its start, which is the send instant (decision 5).
fn wait_ns(worker: anytype) u64 {
    if (worker.submitted) return 0;
    var deadline_ns = @min(worker.now_ns + constants.tick_wait_ns_max, phase.deadline_ns(worker));
    for (worker.memory.connections) |*connection| {
        if (connection.stopped) continue;
        if (connection.dirty) return 0;
        if (connection.wake_ns) |wake_ns| deadline_ns = @min(deadline_ns, wake_ns);
    }
    return timed_wait_ns(deadline_ns -| worker.now_ns, worker.options.busy_poll);
}

/// The wait of a tick with nothing to submit, `wait` from its deadline: it ends
/// `wake_margin_ns` early, and the worker polls the rest. With `--busy-poll` the worker never
/// blocks (decision 28).
pub fn timed_wait_ns(wait: u64, busy_poll: bool) u64 {
    if (busy_poll or wait <= constants.wake_margin_ns) return 0;
    return wait - constants.wake_margin_ns;
}

/// Whether `connection` needs a turn at `now_ns`.
fn due(connection: anytype, now_ns: u64) bool {
    if (connection.stopped) return false;
    if (connection.dirty) return true;
    const wake_ns = connection.wake_ns orelse return false;
    return wake_ns <= now_ns;
}

/// Turns each connection that needs it. A turn whose handler ran asks for another at once, so
/// the passes repeat, up to `turn_passes_max`.
fn turn_connections(worker: anytype) void {
    for (0..constants.turn_passes_max) |_| {
        var turned = false;
        for (worker.memory.connections) |*connection| {
            if (!due(connection, worker.now_ns)) continue;
            turn(worker, connection);
            turned = true;
        }
        if (!turned) return;
    }
}

fn turn(worker: anytype, connection: anytype) void {
    const operations = &worker.turn_operations;
    connection.dirty = false;
    connection.wake_ns = null;
    const turned = connection.client.turn(worker.now_ns, operations);
    for (operations[0..turned.operations]) |*operation| adapter.submit(worker, connection, operation);
    switch (turned.wait) {
        .now => connection.dirty = true,
        .at_ns => |at_ns| connection.wake_ns = at_ns,
        .none => {},
    }
}

/// The adapter submitted a send of `connection`: each request the client took before it waits
/// for the next tick's reading as its send instant. A send before the connection is reported
/// carries a handshake and no request.
pub fn send_submitted(worker: anytype, connection: anytype) void {
    if (!connection.connected) return;
    for (connection.slots) |*slot| {
        if (slot.state != .taken) continue;
        slot.state = .submitted;
        worker.stamps_due = true;
    }
}

const testing = std.testing;

test "decision 28: a timed wait ends the wake margin before its deadline, and --busy-poll never waits" {
    const margin = constants.wake_margin_ns;
    try testing.expectEqual(0, timed_wait_ns(0, false));
    try testing.expectEqual(0, timed_wait_ns(margin, false));
    try testing.expectEqual(1, timed_wait_ns(margin + 1, false));
    try testing.expectEqual(constants.tick_wait_ns_max - margin, timed_wait_ns(constants.tick_wait_ns_max, false));
    try testing.expectEqual(0, timed_wait_ns(constants.tick_wait_ns_max, true));
}

/// A clock for the test below, which counts its reads.
const FakeClock = struct {
    reading_ns: u64,
    reads: u32 = 0,

    fn now_ns(clock: *FakeClock) u64 {
        clock.reads += 1;
        return clock.reading_ns;
    }
};

test "decision 36: a response ends at the clock read after a tick that returned events" {
    const tick_ns: u64 = 4_000;
    var clock: FakeClock = .{ .reading_ns = tick_ns + constants.wake_margin_ns };
    try testing.expectEqual(clock.reading_ns, end_ns(1, tick_ns, &clock));
    try testing.expectEqual(1, clock.reads);
    // A tick that returned no events keeps its own reading, and reads no clock.
    try testing.expectEqual(tick_ns, end_ns(0, tick_ns, &clock));
    try testing.expectEqual(1, clock.reads);
}
