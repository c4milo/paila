//! The phases of a worker's run (docs/design.md §2 and §7): the preamble, the wait for a step's
//! start, the step's plan and its drain, and the stop. A ladder repeats the wait, the plan and the
//! drain once a step (decision 34). Each function takes the worker (`worker.zig`).
const std = @import("std");
const assert = std.debug.assert;
const plan = @import("plan");
const constants = @import("constants.zig");
const cpu_time = @import("cpu_time.zig");
const datagram = @import("worker_datagram.zig");
const exchange = @import("worker_exchange.zig");
const ErrorKind = @import("error_kind.zig").ErrorKind;

/// The start that means no start: the main thread stores it when no connection of the run
/// passed its preamble.
pub const no_start = std.math.maxInt(u64);

/// Starts each connection's client, and sends the preamble: one GET of the first URL on each
/// connection, so each is open before the plan runs (decision 8).
pub fn open(worker: anytype) !void {
    const options = &worker.options;
    const speaks_quic = comptime @TypeOf(worker.*).speaks_quic;
    // A client that speaks h3 has a UDP socket of the family of the server's address.
    const ipv4 = options.address.len == @sizeOf(u32);
    for (worker.memory.connections, 0..) |*connection, index| {
        connection.worker = worker;
        connection.index = @intCast(index);
        connection.connected = false;
        connection.connects = 0;
        connection.dirty = false;
        connection.wake_ns = null;
        connection.stopped = false;
        connection.descriptors = @splat(null);
        connection.held = @splat(@splat(.{}));
        connection.slots = worker.memory.slots[index * options.streams ..][0..options.streams];
        for (connection.slots) |*slot| slot.state = .free;
        if (speaks_quic and !datagram.open(worker, connection)) return error.DatagramSocketRefused;
        try connection.client.init(&.{
            .destination = .{ .addresses = &worker.addresses, .port = options.port },
            .pool = .{
                .cpu_features = options.cpu_features,
                .authority = options.authority,
                .tls = options.tls,
                .protocols = switch (options.protocol) {
                    .h11 => .{ .h2 = false, .h3 = false },
                    // In cleartext, a client that speaks h2 alone starts with its preface (RFC 9113
                    // §3.3). Over TLS, the pool offers the one protocol in ALPN (RFC 7301 §3.1).
                    .h2 => .{ .h11 = false, .h3 = false },
                    // RFC 9114 §3.1: the run opens QUIC with no Alt-Svc of a TCP response.
                    .h3 => .{ .h11 = false, .h2 = false, .prefer = .quic },
                },
            },
            // The adapter's features (decision 20): segments on Linux, and the ECN codepoint.
            .datagram = if (!speaks_quic) .{} else if (ipv4) .{ .ipv4 = .{ .segments = datagram.features.segments, .ecn = datagram.features.ecn } } else .{ .ipv6 = .{ .segments = datagram.features.segments, .ecn = datagram.features.ecn } },
            .now = .{ .unix_seconds = options.unix_seconds, .monotonic_ns = worker.now_ns },
        }, connection);
    }
    worker.phase = .preamble;
    worker.preamble_start_ns = worker.now_ns;
    for (worker.memory.connections) |*connection| {
        const first: plan.Send = .{ .connection = connection.index, .planned_ns = worker.now_ns, .url = 0, .queued = false };
        worker.tally.preamble_requests += 1;
        if (exchange.hand(worker, connection, &first, true)) {
            worker.preamble_left += 1;
            continue;
        }
        worker.tally.preamble_failed += 1;
        worker.tally.count_error(.preamble_failed);
    }
}

/// The instant the phase needs the worker next, which bounds the tick's wait.
pub fn deadline_ns(worker: anytype) u64 {
    return switch (worker.phase) {
        .preamble => worker.preamble_start_ns + constants.preamble_ns_max,
        .waiting => worker.now_ns + constants.start_poll_ns,
        .plan => @min(worker.pacer.next_planned_ns() orelse worker.now_ns, timeout_scan_ns(worker)),
        .drain => @min(worker.drain_end_ns, timeout_scan_ns(worker)),
        .stopping => worker.stop_end_ns,
        .done => worker.now_ns,
    };
}

/// The instant of the next look for a request past its timeout, or none with no timeout.
fn timeout_scan_ns(worker: anytype) u64 {
    if (worker.options.timeout_ns == null) return std.math.maxInt(u64);
    return worker.timeout_scan_ns;
}

/// The phase's own work in one cycle, after the completions and before the turns.
pub fn step(worker: anytype) void {
    switch (worker.phase) {
        .preamble => preamble(worker),
        .waiting => waiting(worker),
        .plan => {
            exchange.expire(worker);
            planning(worker);
        },
        .drain => {
            exchange.expire(worker);
            draining(worker);
        },
        .stopping => stopping(worker),
        .done => {},
    }
}

/// The preamble ends when each connection answered, or at its bound. The worker then publishes
/// the instant, which the main thread reads.
fn preamble(worker: anytype) void {
    const expired = worker.now_ns >= worker.preamble_start_ns + constants.preamble_ns_max;
    if (worker.preamble_left > 0 and !expired) return;
    if (worker.preamble_left > 0) {
        // A connection with no response by the bound counts as failed, and the plan starts.
        const cancelled = exchange.cancel_all(worker);
        assert(cancelled == worker.preamble_left);
        worker.tally.preamble_failed += cancelled;
        worker.tally.preamble_errors[@intFromEnum(ErrorKind.timeout)] += cancelled;
        worker.tally.errors[@intFromEnum(ErrorKind.preamble_failed)] += cancelled;
        worker.preamble_left = 0;
    }
    worker.tally.preamble_ns = worker.now_ns - worker.preamble_start_ns;
    worker.phase = .waiting;
    worker.ready_ns.store(@max(worker.now_ns, 1), .release);
}

/// Reads the start of the next step, which the main thread stores once each worker is ready. The
/// cell holds the last step's start until then.
fn waiting(worker: anytype) void {
    const start_ns = worker.options.start_ns.load(.acquire);
    if (start_ns == 0 or start_ns == worker.start_ns) return;
    // No connection passed its preamble, or the ladder stopped: no step starts.
    if (start_ns == no_start) return stop(worker);
    assert(start_ns > worker.start_ns);
    begin_step(worker, start_ns);
}

/// Starts the plan of step `worker.step` at `start_ns`. The first step holds the warm-up. A later
/// step's tally holds the rows of its seconds alone, and the main thread read the step before.
fn begin_step(worker: anytype, start_ns: u64) void {
    const options = &worker.options;
    const planned = options.steps[worker.step];
    const first = worker.step == 0;
    if (!first) {
        const warmup_seconds = options.warmup_ns / constants.ns_per_s;
        worker.tally.restart(worker.memory.rows[0 .. worker.memory.rows.len - warmup_seconds]);
        worker.cpu_counted = false;
    }
    worker.start_ns = start_ns;
    worker.pacer.init(&.{
        .schedule = .{ .start_ns = start_ns, .rate = planned.rate, .count = planned.count, .workers = options.workers, .worker = options.worker, .pattern = options.pattern },
        .urls = @intCast(options.paths.len),
        .streams = options.streams,
    }, worker.memory.in_flight, worker.memory.entries);
    worker.tally.begin(start_ns, if (first) options.warmup_ns else 0);
    worker.phase = .plan;
    planning(worker);
}

fn planning(worker: anytype) void {
    count_cpu_from_measured(worker);
    exchange.take_due(worker);
    if (worker.pacer.next_planned_ns() != null) return;
    // The plan has no more requests. The drain waits for the ones in flight and in the queue.
    worker.drain_end_ns = worker.now_ns + constants.drain_ns_max;
    worker.phase = .drain;
    draining(worker);
}

/// What the pacer tells of each request that the drain's end left in the queue: the request is
/// unanswered, in the row of its planned second.
fn Unanswered(comptime Tally: type) type {
    return struct {
        tally: *Tally,

        pub fn unanswered(left: *@This(), planned_ns: u64) void {
            left.tally.count_end(planned_ns, .unanswered);
        }
    };
}

/// Sums the rows into the tally's counts. INV-1: the rows hold each request that the pacer
/// planned, with the end that the pacer counted.
fn close_tally(worker: anytype) void {
    const tally = &worker.tally;
    tally.close();
    tally.errors[@intFromEnum(ErrorKind.no_response)] += tally.counts.unanswered;
    inline for (@typeInfo(plan.Counts).@"struct".fields) |field| {
        const counted = @field(tally.counts, field.name) + @field(tally.warmup, field.name);
        if (counted != @field(worker.pacer.counts, field.name)) {
            std.debug.panic("paila: INV-1: the rows count {d} {s} and the plan {d}", .{ counted, field.name, @field(worker.pacer.counts, field.name) });
        }
    }
}

/// The drain ends when each request ended, or at its bound, where each request left ends
/// `unanswered` (decision 10).
fn draining(worker: anytype) void {
    if (!worker.pacer.done()) {
        if (worker.now_ns < worker.drain_end_ns) return;
        _ = exchange.cancel_all(worker);
        var left: Unanswered(@TypeOf(worker.tally)) = .{ .tally = &worker.tally };
        worker.pacer.abandon(&left);
    }
    close_tally(worker);
    count_cpu_from_measured(worker);
    worker.tally.cpu_ns = cpu_time.thread_ns() - worker.cpu_start_ns;
    worker.tally.drain_ns = worker.now_ns - (worker.drain_end_ns - constants.drain_ns_max);
    end_step(worker);
}

/// Publishes the end of a step, whose tally the main thread may then read. After the last step
/// the worker stops. After another it waits for the next step's start, or for `no_start`.
fn end_step(worker: anytype) void {
    worker.step += 1;
    worker.ready_ns.store(@max(worker.now_ns, 1), .release);
    worker.steps_ended.store(worker.step, .release);
    if (worker.step == worker.options.steps.len) return stop(worker);
    worker.phase = .waiting;
}

/// Starts the count of the worker's CPU time at the first cycle of the measured seconds, so a
/// warm-up's CPU time counts in no share of the plan's time (decision 23). The drain ends no
/// earlier than the plan's last instant, so it starts the count where no cycle of the plan did.
fn count_cpu_from_measured(worker: anytype) void {
    if (worker.cpu_counted) return;
    if (worker.now_ns < worker.tally.measure_from_ns) return;
    worker.cpu_start_ns = cpu_time.thread_ns();
    worker.cpu_counted = true;
}

/// Asks each client to close its connection.
fn stop(worker: anytype) void {
    for (worker.memory.connections) |*connection| {
        connection.client.shutdown();
        connection.dirty = true;
    }
    worker.stop_end_ns = worker.now_ns + constants.stop_ns_max;
    worker.phase = .stopping;
}

/// The stop ends when each client has closed its connection, or at its bound. A client that has
/// not stopped by then keeps its memory, and the process ends with it.
fn stopping(worker: anytype) void {
    var left: u32 = 0;
    for (worker.memory.connections) |*connection| {
        if (connection.stopped) continue;
        if (!connection.client.stopped()) {
            left += 1;
            continue;
        }
        connection.client.deinit();
        connection.stopped = true;
        if (comptime @TypeOf(worker.*).speaks_quic) datagram.close(connection);
    }
    if (left == 0 or worker.now_ns >= worker.stop_end_ns) worker.phase = .done;
}
