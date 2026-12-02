//! Check 1 of docs/design.md §14: the pacer on a clock that the test controls, against a model
//! of a server. The model answers each request a fixed time after its send, and answers nothing
//! in a stall. The test passes each instant to the pacer, so a run takes no real time and gives
//! the same result each time.
const std = @import("std");
const assert = std.debug.assert;
const testing = std.testing;
const pacer_module = @import("pacer.zig");
const request_queue = @import("request_queue.zig");

const Pacer = pacer_module.Pacer;
const Send = pacer_module.Send;

/// A server on the test's clock.
const Server = struct {
    /// The time from a request's send to its answer, outside a stall.
    service_ns: u64,
    /// The start of the first stall, the time from one stall's start to the next, and how long
    /// a stall lasts. A `stall_ns` of 0 is a server that never stalls.
    stall_first_ns: u64,
    stall_period_ns: u64,
    stall_ns: u64,

    /// The end of the stall that holds `instant_ns`, or null outside a stall.
    fn stall_end_ns(server: *const Server, instant_ns: u64) ?u64 {
        if (server.stall_ns == 0 or instant_ns < server.stall_first_ns) return null;
        const into_period_ns = (instant_ns - server.stall_first_ns) % server.stall_period_ns;
        if (into_period_ns >= server.stall_ns) return null;
        return instant_ns - into_period_ns + server.stall_ns;
    }

    /// The instant the answer to a request sent at `sent_ns` ends. An answer that falls in a
    /// stall waits for the stall's end.
    fn answered_ns(server: *const Server, sent_ns: u64) u64 {
        const answered = sent_ns + server.service_ns;
        return server.stall_end_ns(answered) orelse answered;
    }
};

/// A request in flight in the model.
const Flight = struct {
    answered_ns: u64,
    sent_ns: u64,
    planned_ns: u64,
    connection: u32,
};

/// The most requests in flight a test's window allows, and the most entries a test's queue holds.
const flights_max = 64;
const entries_max = 1_024;

/// One run of a pacer against a server. The answers leave in the order of the sends, because
/// each answer comes a fixed time after its send, or at the end of one stall.
const Simulation = struct {
    pacer: Pacer,
    server: Server,
    flights: [flights_max]Flight,
    head: u32,
    len: u32,
    in_flight: [flights_max]u16,
    entries: [entries_max]request_queue.Entry,
    /// The requests the model sent, and the planned instant of the last one.
    sent: u64,
    last_planned_ns: ?u64,

    fn init(simulation: *Simulation, options: *const Pacer.Options, connections: u32, queue_len: u32, server: Server) void {
        assert(connections * options.streams <= flights_max and queue_len <= entries_max);
        simulation.server = server;
        simulation.head = 0;
        simulation.len = 0;
        simulation.sent = 0;
        simulation.last_planned_ns = null;
        simulation.pacer.init(options, simulation.in_flight[0..connections], simulation.entries[0..queue_len]);
    }

    fn send(simulation: *Simulation, request: Send, now_ns: u64) void {
        // The requests leave in the order of the plan, and none leaves twice.
        if (simulation.last_planned_ns) |last| assert(request.planned_ns > last);
        assert(request.planned_ns <= now_ns);
        simulation.last_planned_ns = request.planned_ns;
        simulation.sent += 1;
        simulation.flights[(simulation.head + simulation.len) % flights_max] = .{
            .answered_ns = simulation.server.answered_ns(now_ns),
            .sent_ns = now_ns,
            .planned_ns = request.planned_ns,
            .connection = request.connection,
        };
        simulation.len += 1;
    }

    /// Ends the oldest request in flight, and sends the request that takes its stream.
    fn answer(simulation: *Simulation, visitor: anytype) void {
        const flight = simulation.flights[simulation.head];
        simulation.head = (simulation.head + 1) % flights_max;
        simulation.len -= 1;
        visitor.answered(&flight);
        const next = simulation.pacer.finished(flight.connection, .answered) orelse return;
        assert(next.queued);
        simulation.send(next, flight.answered_ns);
    }

    fn plan(simulation: *Simulation, now_ns: u64) void {
        for (0..entries_max + flights_max) |_| {
            const due = simulation.pacer.next_due(now_ns) orelse return;
            if (due == .send) simulation.send(due.send, now_ns);
        }
        unreachable;
    }

    /// Runs the plan to its end, or to `stop_ns` when that comes first. An answer and a planned
    /// instant at one instant go in that order, so the answer's stream is free for the request.
    fn run(simulation: *Simulation, stop_ns: u64, steps_max: u64, visitor: anytype) void {
        for (0..steps_max) |_| {
            const answer_ns: ?u64 = if (simulation.len > 0) simulation.flights[simulation.head].answered_ns else null;
            const planned_ns = simulation.pacer.next_planned_ns();
            const now_ns = @min(answer_ns orelse std.math.maxInt(u64), planned_ns orelse std.math.maxInt(u64));
            if (now_ns == std.math.maxInt(u64) or now_ns > stop_ns) return;
            if (answer_ns == now_ns) simulation.answer(visitor) else simulation.plan(now_ns);
        }
        unreachable;
    }
};

test "check 1: a stall of 50 ms shows in the latency of each request planned in it" {
    const ms = 1_000_000;
    const server: Server = .{ .service_ns = 100_000, .stall_first_ns = 300 * ms, .stall_period_ns = 1_000 * ms, .stall_ns = 50 * ms };
    const Visitor = struct {
        server: Server,
        planned_in_stall: u64 = 0,
        slow_from_plan: u64 = 0,
        slow_from_send: u64 = 0,
        held_whole_stall: bool = true,

        fn answered(visitor: *@This(), flight: *const Flight) void {
            const slow_ns = 10 * ms;
            if (flight.answered_ns - flight.planned_ns >= slow_ns) visitor.slow_from_plan += 1;
            if (flight.answered_ns - flight.sent_ns >= slow_ns) visitor.slow_from_send += 1;
            const stall_end_ns = visitor.server.stall_end_ns(flight.planned_ns) orelse return;
            visitor.planned_in_stall += 1;
            // The latency counts from the planned instant, so it holds the rest of the stall.
            if (flight.answered_ns < stall_end_ns) visitor.held_whole_stall = false;
        }
    };
    var visitor: Visitor = .{ .server = server };
    var simulation: Simulation = undefined;
    // 10,000 requests a second for 2 s, on 4 connections of one request each.
    simulation.init(&.{
        .schedule = .{ .start_ns = 0, .rate = 10_000, .count = 20_000, .workers = 1, .worker = 0 },
        .urls = 1,
        .streams = 1,
    }, 4, entries_max, server);
    simulation.run(std.math.maxInt(u64) - 1, 100_000, &visitor);

    try testing.expect(simulation.pacer.done());
    try testing.expectEqual(20_000, simulation.pacer.counts.answered);
    try testing.expectEqual(0, simulation.pacer.counts.refused);
    // Two stalls of 50 ms at 10,000 requests a second: 500 planned instants in each.
    try testing.expectEqual(1_000, visitor.planned_in_stall);
    try testing.expect(visitor.held_whole_stall);
    // From the plan, the requests of the last 40 ms of each stall are over 10 ms late at least.
    try testing.expect(visitor.slow_from_plan >= 800);
    // From each send, only the requests in flight in a stall are slow: the window of 4, twice.
    // A latency counted from the send hides the stall, which is the coordinated omission.
    try testing.expect(visitor.slow_from_send <= 8);
    try testing.expect(visitor.slow_from_send > 0);
}

/// A fixed sequence for the seeded runs below: SplitMix64.
const Sequence = struct {
    state: u64,

    const increment: u64 = 0x9E3779B97F4A7C15;
    const multiplier_first: u64 = 0xBF58476D1CE4E5B9;
    const multiplier_second: u64 = 0x94D049BB133111EB;
    const shift_first: u6 = 30;
    const shift_second: u6 = 27;
    const shift_last: u6 = 31;

    fn next(sequence: *Sequence) u64 {
        sequence.state +%= increment;
        var mixed = sequence.state;
        mixed = (mixed ^ (mixed >> shift_first)) *% multiplier_first;
        mixed = (mixed ^ (mixed >> shift_second)) *% multiplier_second;
        return mixed ^ (mixed >> shift_last);
    }

    /// A value from `least` to `most`.
    fn between(sequence: *Sequence, least: u64, most: u64) u64 {
        return least + sequence.next() % (most - least + 1);
    }
};

/// The most steps a seeded run takes for each request: its plan, its send and its answer, and
/// one to spare.
const steps_per_request_max = 4;

const Totals = struct { refused: u64 = 0, unanswered: u64 = 0, queued: u64 = 0, answered: u64 = 0 };

/// One seeded run that stops a little after the plan's last instant, as a drain does.
fn seeded_run(seed: u64, totals: *Totals) !void {
    const Ignore = struct {
        fn answered(_: *@This(), _: *const Flight) void {}
    };
    var ignore: Ignore = .{};
    var sequence: Sequence = .{ .state = seed };
    const rate = sequence.between(1_000, 50_000);
    const count = rate / 4;
    const connections: u32 = @intCast(sequence.between(1, 8));
    const streams: u16 = @intCast(sequence.between(1, 4));
    const server: Server = .{
        .service_ns = sequence.between(20_000, 2_000_000),
        .stall_first_ns = sequence.between(0, 100_000_000),
        .stall_period_ns = 100_000_000,
        .stall_ns = sequence.between(0, 30_000_000),
    };
    var simulation: Simulation = undefined;
    simulation.init(&.{
        .schedule = .{ .start_ns = seed, .rate = rate, .count = count, .workers = 1, .worker = 0 },
        .urls = 5,
        .streams = streams,
    }, connections, @intCast(sequence.between(1, 64)), server);
    const plan_end_ns = seed + 250_000_000;
    simulation.run(plan_end_ns + sequence.between(0, 5_000_000), steps_per_request_max * count + flights_max, &ignore);

    const pacer = &simulation.pacer;
    const left_in_flight = pacer.window.total;
    var seen: pacer_module.Unanswered = .{};
    if (!pacer.done()) pacer.abandon(&seen);
    const counts = pacer.counts;
    // INV-1: each planned request ended in exactly one way.
    try testing.expectEqual(count, counts.planned);
    try testing.expectEqual(counts.planned, counts.answered + counts.failed + counts.refused + counts.unanswered);
    // Each request the model sent was answered, or was in flight at the end.
    try testing.expectEqual(simulation.sent, counts.answered + left_in_flight);
    try testing.expect(counts.queued <= counts.planned - counts.refused);
    totals.refused += counts.refused;
    totals.unanswered += counts.unanswered;
    totals.queued += counts.queued;
    totals.answered += counts.answered;
}

test "INV-1: each planned request ends in exactly one way, over 64 seeded runs" {
    var totals: Totals = .{};
    for (1..65) |seed| try seeded_run(seed, &totals);
    // The runs meet each end: a server that keeps up, a full queue, and requests left at the end.
    try testing.expect(totals.answered > 0 and totals.queued > 0);
    try testing.expect(totals.refused > 0 and totals.unanswered > 0);
}
