//! The cycle of a worker's loop (docs/design.md §7). Each function takes the worker
//! (`worker.zig`).
const std = @import("std");
const assert = std.debug.assert;
const colibri = @import("colibri");
const stdx = @import("stdx");
const constants = @import("constants.zig");
const adapter = @import("worker_adapter.zig");
const cpu_time = @import("cpu_time.zig");
const datagram = @import("worker_datagram.zig");
const exchange = @import("worker_exchange.zig");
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
    exchange.stamp_sends(worker);
    for (worker.memory.events[0..count]) |event| adapter.complete(worker, event);
    phase.step(worker);
    turn_connections(worker);
    worker.counters.publish(&worker.local);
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
    const wait = deadline_ns -| worker.now_ns;
    return if (wait < constants.wait_ns_min) 0 else wait;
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
    const Worker = @TypeOf(worker.*);
    var operations: [Worker.operations_per_turn_max]colibri.Operation = undefined;
    connection.dirty = false;
    connection.wake_ns = null;
    const turned = connection.client.turn(worker.now_ns, &operations);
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
    for (&connection.slots) |*slot| {
        if (slot.state != .taken) continue;
        slot.state = .submitted;
        worker.stamps_due = true;
    }
}
