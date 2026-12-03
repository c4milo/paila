//! One run on the main thread (docs/design.md §5, §9 and §11): it maps each worker's memory,
//! starts the threads, stores the start once each preamble has ended, starts each later step of a
//! ladder (decision 34), prints the progress, and writes the report.
const std = @import("std");
const assert = std.debug.assert;
const arguments = @import("arguments");
const urls = @import("urls");
const plan = @import("plan");
const verdict = @import("verdict");
const report = @import("report");
const stdx = @import("stdx");
const worker_module = @import("worker");
const constants = @import("constants.zig");
const memory = @import("memory.zig");
const request_parts = @import("request_parts.zig");
const system_clock = @import("system_clock.zig");
const progress = @import("run_progress.zig");
const ladder_module = @import("run_ladder.zig");
const summary = @import("run_summary.zig");
const terminal = @import("terminal.zig");

pub const Context = struct {
    io: std.Io,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    /// The CPU's features, which the program detects once.
    cpu_features: stdx.platform.CpuFeatures,
    /// How the run's numbers are made, which the report writes (decision 22).
    environment: report.Environment,
    /// What each request carries beside its URL (decision 24).
    parts: request_parts.Parts,
    /// What the run writes to a terminal (decision 29).
    forms: terminal.Forms = .{},
};

/// Runs the plan of `options` against `address` with workers of type `Worker`, and returns the
/// exit status.
pub fn run(
    comptime Worker: type,
    protocol: worker_module.Protocol,
    tls: ?worker_module.Tls,
    context: *const Context,
    options: *const arguments.Options,
    parsed: *const urls.Parsed,
    address: worker_module.Address,
) !u8 {
    const workers_count = workers_of(options);
    const pattern = pattern_of(options);
    const steps = ladder_module.steps_of(options, pattern, try memory.slice(worker_module.Step, options.rates().len));
    var start: std.atomic.Value(u64) = .init(0);
    const workers = try memory.slice(*Worker, workers_count);
    const threads = try memory.slice(std.Thread, workers_count);
    for (workers, 0..) |*made, index| {
        made.* = try make_worker(Worker, &.{
            .worker = @intCast(index),
            .workers = workers_count,
            .core = if (options.cpus_count > 0) options.cores()[index] else null,
            .steps = steps,
            .warmup_ns = options.warmup_seconds * constants.ns_per_s,
            .pattern = pattern,
            .timeout_ns = options.timeout_ns,
            .busy_poll = options.busy_poll,
            .protocol = protocol,
            .streams = options.streams,
            .paths = parsed.paths,
            .authority = parsed.origin.authority,
            .method = options.method_named(),
            .headers = context.parts.headers,
            .body = context.parts.body,
            .grpc = options.grpc,
            .address = address,
            .port = parsed.origin.port,
            .cpu_features = context.cpu_features,
            .tls = tls,
            .unix_seconds = system_clock.unix_seconds(context.io),
            .start_ns = &start,
        }, options.connections, options.warmup_seconds + options.seconds);
    }
    for (workers, threads) |made, *thread| thread.* = try std.Thread.spawn(.{}, Worker.run, .{made});

    const started = store_start(Worker, context, workers, &start, options.connections);
    const ladder = try memory.one(ladder_module.Ladder);
    if (started) {
        try ladder.init(context.io, workers.len, options, steps, &start);
        watch_steps(Worker, context, workers, ladder);
    }
    for (threads) |thread| thread.join();
    for (workers, 0..) |made, index| {
        const failure = made.failure orelse continue;
        try context.err.print("paila: worker {d}: its loop failed: {t}\n", .{ index, failure });
        return constants.exit_not_started;
    }
    if (!started) {
        try not_started(Worker, context, workers);
        return constants.exit_not_started;
    }
    // The last step ended as the workers stopped.
    ladder_module.poll(ladder, workers);
    const answered = try summary.write(Worker, context, options, pattern, workers, ladder);
    // Decision 27: a plan whose requests got no response at all fails a script that runs it.
    return if (answered == 0) constants.exit_none_answered else constants.exit_ran;
}

/// Prints the progress, and starts each step of a ladder, until each worker has ended. The
/// progress stops at its last line, and a run with no progress shows none, so the main thread
/// then waits by itself (decision 34).
fn watch_steps(comptime Worker: type, context: *const Context, workers: []const *Worker, ladder: *ladder_module.Ladder) void {
    const waiter: ladder_module.Waiter(Worker) = .{ .ladder = ladder, .workers = workers };
    const plan_s: u32 = @intCast(ladder.warmup_seconds + ladder.seconds * ladder.steps.len);
    if (context.forms.progress != .none) progress.watch(Worker, context, workers, plan_s, &waiter);
    for (0..constants.ladder_waits_max) |_| {
        if (progress.ended(Worker, workers)) return;
        waiter.wait();
    }
}

/// Says that the plan did not start, and why each connection's preamble failed (decision 27).
fn not_started(comptime Worker: type, context: *const Context, workers: []const *Worker) !void {
    try context.err.writeAll("paila: no connection passed its preamble, so the plan did not start:");
    var named: u32 = 0;
    for (0..worker_module.ErrorKind.count) |kind| {
        var count: u64 = 0;
        for (workers) |made| count += made.tally.preamble_errors[kind];
        if (count == 0) continue;
        try context.err.print("{s} {s}: {d}", .{ if (named == 0) "" else ",", @as(worker_module.ErrorKind, @enumFromInt(kind)).name(), count });
        named += 1;
    }
    try context.err.writeAll(if (named == 0) " no cause named\n" else "\n");
}

/// The pattern of the plan's instants that the command line names (decision 25). A ramp spans
/// the plan's seconds: the command line refuses a warm-up beside one.
pub fn pattern_of(options: *const arguments.Options) plan.Pattern {
    if (options.burst_count > 0) return .{ .bursts = .{ .period_ns = options.burst_period_ns, .count = options.burst_count } };
    if (options.ramp_to) |end_rate| return .{ .ramp = .{ .end_rate = end_rate, .seconds = options.seconds } };
    if (options.random) return .{ .random = .{ .seed = options.seed orelse constants.seed_default } };
    return .even;
}

/// The workers of a run: one for each core of `--cpus`, or else one a core at most, and no
/// worker with no connection (decisions 7 and 22).
fn workers_of(options: *const arguments.Options) u32 {
    if (options.cpus_count > 0) return @min(options.cpus_count, options.connections);
    const cores: u32 = @intCast(@min(std.Thread.getCpuCount() catch 1, arguments.constants.workers_max));
    return @min(@min(options.workers orelse cores, cores), options.connections);
}

/// Maps one worker and its memory: its share of the connections, its loop, its window and its
/// queue.
fn make_worker(comptime Worker: type, options: *const worker_module.Options, connections: u32, seconds: u32) !*Worker {
    // Connection k belongs to worker k mod workers.
    const share = (connections - options.worker - 1) / options.workers + 1;
    const made = try memory.one(Worker);
    made.init(options, .{
        .connections = try memory.slice(Worker.Connection, share),
        .slots = try memory.slice(Worker.Slot, share * options.streams),
        .events = try memory.slice(worker_module.Event, worker_module.constants.events_per_tick_max),
        .loop = try memory.aligned(.fromByteUnits(worker_module.loop_alignment), Worker.loop_bytes(share)),
        .in_flight = try memory.slice(u16, share),
        .entries = try memory.slice(plan.QueueEntry, plan.constants.queue_requests_max),
        .rows = try memory.slice(worker_module.Row, seconds),
        .datagrams = if (Worker.speaks_quic) try memory.aligned(.fromByteUnits(worker_module.datagram_group_alignment), worker_module.datagram_group_bytes) else &.{},
    });
    return made;
}

/// Waits for each worker's preamble, then stores the start: the latest of the workers' readings
/// and a margin, so each worker reads the start before it comes. Stores no start, and returns
/// false, when no connection passed its preamble.
fn store_start(
    comptime Worker: type,
    context: *const Context,
    workers: []const *Worker,
    start: *std.atomic.Value(u64),
    connections: u32,
) bool {
    // The progress shows the connections while their preambles run (decision 32).
    var shown: progress.Connecting = .init(context.io);
    defer shown.end(context);
    var ready_ns: u64 = 0;
    for (0..constants.ready_polls_max) |_| {
        ready_ns = latest_ready(Worker, workers) orelse {
            shown.show(Worker, context, workers, connections);
            system_clock.sleep_ms(context.io, constants.poll_ms);
            continue;
        };
        break;
    }
    // A worker stores its instant after its counts, so the main thread may read them now.
    var failed: u32 = 0;
    for (workers) |made| failed += made.tally.preamble_failed;
    const started = ready_ns != 0 and failed < connections;
    start.store(if (started) ready_ns + worker_module.constants.start_margin_ns else worker_module.no_start, .release);
    return started;
}

/// The latest instant a worker's preamble ended at, or null while one still runs.
fn latest_ready(comptime Worker: type, workers: []const *Worker) ?u64 {
    var latest: u64 = 0;
    for (workers) |made| {
        const ready_ns = made.ready_ns.load(.acquire);
        if (ready_ns == 0) return null;
        latest = @max(latest, ready_ns);
    }
    return latest;
}
