//! One worker of a run (docs/design.md §7): one Rotor loop on one thread, the hosted colibri
//! clients of its connections, its pacer and its tallies. A worker shares nothing with another.
//! It reads the start of each step's plan from one cell that the main thread stores, and
//! publishes its counters for `--progress`. A run of one rate has one step, and a ladder one step
//! a rate (decision 34).
//!
//! The worker's work is in four files beside this one, each of free functions that take the
//! worker: `worker_cycle.zig` runs the loop's cycle, `worker_adapter.zig` does each operation of a
//! client on the loop, `worker_exchange.zig` hands requests to connections and counts how each
//! ends, and `worker_phase.zig` moves the run from the preamble to the plan, the drain and the
//! stop.
const std = @import("std");
const assert = std.debug.assert;
const rotor = @import("rotor");
const colibri = @import("colibri");
const stdx = @import("stdx");
const plan = @import("plan");

pub const constants = @import("constants.zig");

const files = struct {
    pub const counters = @import("counters.zig");
    pub const cpu_time = @import("cpu_time.zig");
    pub const error_kind = @import("error_kind.zig");
    pub const grpc_status = @import("grpc_status.zig");
    pub const loop_clock = @import("loop_clock.zig");
    pub const placement = @import("placement.zig");
    pub const tally = @import("tally.zig");
    pub const trust = @import("trust.zig");
    pub const worker_adapter = @import("worker_adapter.zig");
    pub const worker_cycle = @import("worker_cycle.zig");
    pub const worker_datagram = @import("worker_datagram.zig");
    pub const worker_exchange = @import("worker_exchange.zig");
    pub const worker_phase = @import("worker_phase.zig");
};

const client = colibri.client;
const adapter = files.worker_adapter;
const exchange = files.worker_exchange;
const cycle_module = files.worker_cycle;
const datagram = files.worker_datagram;

pub const Tally = files.tally.Tally;
pub const Row = files.tally.Row;
pub const Counters = files.counters.Counters;
pub const ErrorKind = files.error_kind.ErrorKind;
pub const bound_of_most = files.counters.bound_of_most;
pub const lateness_one_in = files.counters.lateness_one_in;
pub const latency_one_in = files.counters.latency_one_in;
/// The TLS value of a run, and the calls that make one (`trust.zig`).
pub const trust = files.trust;
pub const Tls = files.trust.Tls;
pub const no_start = files.worker_phase.no_start;
/// Whether a worker's thread may be held to a core, and the cores the process may run on
/// (decision 22).
pub const core_allowed = files.placement.allowed;
pub const cores_allowed = files.placement.cores_allowed;

/// What the main thread names of colibri and Rotor through this module: a server's address, an
/// event of a loop, and the alignment of a loop's memory.
pub const Address = client.Address;
pub const Header = client.Header;
pub const Event = rotor.Event;
pub const loop_alignment = rotor.memory_alignment;
/// The bytes and the alignment of the receive buffers of a worker that speaks h3.
pub const datagram_group_bytes = datagram.group_bytes;
pub const datagram_group_alignment = datagram.group_alignment;

/// The name of Rotor's backend in this process: `io_uring`, `epoll` or `kqueue`.
pub fn backend_name() []const u8 {
    return @tagName(rotor.backend());
}

/// The client of one connection over TCP: one TCP connection that holds `streams_max` requests
/// at once. Over h2 they are streams. Over h11 the client sends `streams_h11_max` of them one
/// after another, since a pool of one connection pipelines (colibri decision 88). A pool opens
/// one h2 connection (colibri decision 125), so each connection of a worker is a client of its
/// own.
pub const TcpClient = colibri.Client(tcp_capacity, .hosted);
const tcp_capacity: colibri.ClientCapacity = .{ .quic = false, .tcp_connections = 1, .requests = constants.streams_max, .connection_requests = constants.streams_max };
pub const TcpWorker = Worker(TcpClient, constants.streams_max, false);

/// The client of one connection over TCP in a run whose `-s` is `narrow_streams_max` or less,
/// as each h11 run's is (decision 2 as amended on 2026-12-04).
pub const NarrowTcpClient = colibri.Client(narrow_tcp_capacity, .hosted);
const narrow_tcp_capacity: colibri.ClientCapacity = .{ .quic = false, .tcp_connections = 1, .requests = constants.narrow_streams_max, .connection_requests = constants.narrow_streams_max };
pub const NarrowTcpWorker = Worker(NarrowTcpClient, constants.narrow_streams_max, false);

/// The client of one h3 connection: one QUIC connection that holds `streams_max` requests at
/// once, on a UDP socket of its own. Its TCP connection never opens, since the run allows h3
/// alone.
pub const QuicClient = colibri.Client(quic_capacity, .hosted);
const quic_capacity: colibri.ClientCapacity = .{ .quic = true, .tcp_connections = 1, .requests = constants.streams_max, .connection_requests = constants.streams_max };
pub const QuicWorker = Worker(QuicClient, constants.streams_max, true);

/// The client of one h3 connection in a run whose `-s` is `narrow_streams_max` or less.
pub const NarrowQuicClient = colibri.Client(narrow_quic_capacity, .hosted);
const narrow_quic_capacity: colibri.ClientCapacity = .{ .quic = true, .tcp_connections = 1, .requests = constants.narrow_streams_max, .connection_requests = constants.narrow_streams_max };
pub const NarrowQuicWorker = Worker(NarrowQuicClient, constants.narrow_streams_max, true);

/// The protocol each connection of a worker speaks.
pub const Protocol = enum { h11, h2, h3 };

comptime {
    // colibri holds no more requests on one connection, and no deeper pipeline.
    assert(constants.streams_max <= client.constants.limits.connection_requests_max);
    assert(constants.streams_h11_max <= colibri.h11.constants.limits.pipeline_depth_max);
    // Each h11 run holds the narrow clients.
    assert(constants.streams_h11_max <= constants.narrow_streams_max);
    assert(constants.narrow_streams_max < constants.streams_max);
    // Each client holds each request of its window on its one connection. A client that held
    // fewer would keep the rest waiting in its pool, and their sends would read early (§6).
    for ([_]colibri.ClientCapacity{ tcp_capacity, quic_capacity }) |capacity| {
        assert(capacity.tcp_connections == 1);
        assert(capacity.requests == constants.streams_max and capacity.connection_requests == constants.streams_max);
    }
    for ([_]colibri.ClientCapacity{ narrow_tcp_capacity, narrow_quic_capacity }) |capacity| {
        assert(capacity.tcp_connections == 1);
        assert(capacity.requests == constants.narrow_streams_max and capacity.connection_requests == constants.narrow_streams_max);
    }
}

/// Whether a run of `streams` requests on each connection holds the narrow clients (decision 2
/// as amended on 2026-12-04).
pub fn narrow(streams: u16) bool {
    assert(streams >= 1 and streams <= constants.streams_max);
    return streams <= constants.narrow_streams_max;
}

test "decision 2 as amended on 2026-12-04: a run of 16 streams or fewer holds the narrow clients" {
    try std.testing.expect(narrow(1));
    try std.testing.expect(narrow(constants.narrow_streams_max));
    try std.testing.expect(!narrow(constants.narrow_streams_max + 1));
    try std.testing.expect(!narrow(constants.streams_max));
}

/// One step of a run: its rate, and its requests over all workers (decision 34).
pub const Step = struct {
    rate: u64,
    count: u64,
};

/// What the main thread gives each worker.
pub const Options = struct {
    /// Which of the workers this one is.
    worker: u32,
    workers: u32,
    /// The core that the worker's thread is held to, or null to leave it to the system.
    core: ?u16 = null,
    /// The rate of each step and its requests, over all workers: one step, but for a ladder
    /// (decision 34). The first step's requests hold its warm-up's.
    steps: []const Step,
    /// The time at the first step's start whose requests count in no histogram (decision 23).
    warmup_ns: u64 = 0,
    /// Where the planned instants are (decision 25).
    pattern: plan.Pattern = .even,
    /// The time from a request's send at which the worker cancels it, or null (decision 26).
    timeout_ns: ?u64 = null,
    /// `--busy-poll`: the worker never blocks in the kernel, so it reads each response when it
    /// lands and holds its core for the whole run (decision 28).
    busy_poll: bool = false,
    protocol: Protocol,
    /// The requests one connection holds at once.
    streams: u16,
    /// The path of each URL, which the requests ask for in turn, and the origin's authority.
    paths: []const []const u8,
    authority: []const u8,
    /// What each request carries beside its path (decision 24). Each stays in place while the
    /// run lasts.
    method: []const u8 = "GET",
    headers: []const Header = &.{},
    body: []const u8 = "",
    /// `--grpc`: each response's grpc-status counts (decision 31).
    grpc: bool = false,
    /// The server's address, with port 0, and the origin's port.
    address: client.Address,
    port: u16,
    cpu_features: stdx.platform.CpuFeatures,
    /// How each connection judges the server, or null for cleartext.
    tls: ?Tls,
    /// The seconds since 1970, which a TLS trust judges dates at.
    unix_seconds: u64,
    /// The start of a step's plan on the loops' clock. The main thread stores it once each
    /// worker's preamble has ended, and again once each worker ended the step before. 0 until
    /// the first, and `no_start` when no step follows.
    start_ns: *const std.atomic.Value(u64),
};

pub const Phase = enum { preamble, waiting, plan, drain, stopping, done };

/// A worker whose connections are clients of type `Client`, each with `streams_max` requests at
/// once. With `quic`, each client has a UDP socket.
pub fn Worker(comptime Client: type, comptime streams_max: u16, comptime quic: bool) type {
    return struct {
        const Self = @This();

        /// The worker's clients speak h3, on UDP sockets.
        pub const speaks_quic = quic;

        /// One request in flight on a connection, or the room for one.
        pub const Slot = struct {
            pub const State = enum {
                free,
                /// The client took the request.
                taken,
                /// A send of the connection was submitted after that, and waits for its tick.
                submitted,
                /// The tick handed that send to the kernel, at `sent_ns`.
                sent,
            };
            state: State,
            preamble: bool,
            queued: bool,
            /// The connection's `connects` when the client took the request. A send after a
            /// later report waited for the connection to connect again (decision 21).
            connects: u32,
            planned_ns: u64,
            sent_ns: u64,
            id: client.RequestId,
            request: client.Request,
            response: client.Response,
            body: [constants.response_body_bytes_max]u8,
            /// The response's header and trailer sections, under `--grpc` alone (decision 31).
            headers: [constants.grpc_section_bytes_max]u8,
            trailers: [constants.grpc_section_bytes_max]u8,
        };

        /// One connection: its client, the sockets and the operations of the adapter, and the
        /// requests in flight.
        pub const Connection = struct {
            worker: *Self,
            index: u16,
            /// The client reported its connection, and no connect followed.
            connected: bool,
            /// How many times the client reported its connection. It wraps.
            connects: u32,
            /// The client needs a turn in this cycle.
            dirty: bool,
            /// The instant the client's last turn asked for its next, or null for none.
            wake_ns: ?u64,
            stopped: bool,
            descriptors: [Client.sockets_max]?rotor.Descriptor,
            addresses: [Client.sockets_max]rotor.Address,
            held: [Client.sockets_max][constants.socket_operations_max]adapter.Held,
            /// The sends in flight on the UDP socket: a client holds no more than its operations.
            sends: [if (quic) Client.operations_max else 0]datagram.Send,
            /// The requests in flight, or the room for them: `options.streams` slots of the
            /// worker's `memory.slots`.
            slots: []Slot,
            client: Client,

            /// colibri calls it inside a turn when an exchange ends (colibri decision 124).
            pub fn on_finished(connection: *Connection, _: *Client, finished: client.Finished) void {
                exchange.finished(connection.worker, connection, finished);
            }

            /// colibri calls it inside a turn when the connection's handshake is complete.
            pub fn on_connected(connection: *Connection, _: *Client, _: client.Connected) void {
                connection.connected = true;
                connection.connects +%= 1;
                // Decision 26: each connection that the client opened, at the start or after it.
                const worker = connection.worker;
                if (worker.phase == .preamble) worker.opened_at_start += 1 else worker.opened_after_start += 1;
            }
        };

        /// The memory the main thread maps for one worker, once (decision 14).
        pub const Memory = struct {
            connections: []Connection,
            /// The slots of each connection, `options.streams` of them for each, in order. A run
            /// maps the slots of `-s` alone, so a connection takes no room for streams it does not
            /// use.
            slots: []Slot,
            events: []rotor.Event,
            loop: []align(rotor.memory_alignment) u8,
            in_flight: []u16,
            entries: []plan.QueueEntry,
            /// One row for each second of the first step, the warm-up's first (decision 23). A
            /// later step holds no warm-up, so it takes the first rows alone.
            rows: []files.tally.Row,
            /// The receive buffers of the UDP sockets: `datagram_group_bytes`, or none over TCP.
            datagrams: []align(datagram.group_alignment) u8,
        };

        pub const operations_per_turn_max = Client.operations_max + Client.sockets_max;

        options: Options,
        memory: Memory,
        /// The server's address, in place while the clients run: each names it as its destination.
        addresses: [1]client.Address,
        loop: rotor.Loop,
        /// The group of receive buffers of the UDP sockets, which a worker that speaks h3 has.
        datagram_group: rotor.BufferGroup,
        pacer: plan.Pacer,
        tally: Tally,
        local: Counters.Local,
        /// The operations of one client's turn. The turns run one after another, so one array
        /// serves each: in mapped memory, a safe build fills no array on each turn.
        turn_operations: [operations_per_turn_max]colibri.Operation,
        counters: Counters,
        phase: Phase,
        /// The reading of the loop's clock in this cycle.
        now_ns: u64,
        /// The end of each response that this cycle completes: the clock read again after a tick
        /// that returned events, or `now_ns` (decision 36).
        end_ns: u64,
        /// An operation waits for the next tick to reach the kernel, so that tick does not block.
        submitted: bool,
        /// A slot waits for that tick's reading as its send instant.
        stamps_due: bool,
        preamble_left: u32,
        preamble_start_ns: u64,
        /// The step that runs, or that ran last, and the start of its plan.
        step: u32,
        start_ns: u64,
        drain_end_ns: u64,
        /// The instant of the next look for a request past its timeout (decision 26).
        timeout_scan_ns: u64,
        stop_end_ns: u64,
        /// The thread's CPU time at the first cycle of the measured seconds, once `cpu_counted`.
        cpu_start_ns: u64,
        cpu_counted: bool,
        /// The connections that the clients opened in the preamble, and after it, when a server
        /// closed one (decision 26). The main thread reads them once the thread has ended.
        opened_at_start: u64,
        opened_after_start: u64,
        /// The instant the worker's preamble ended, and then the instant it ended its last step,
        /// which the main thread reads. 0 until the preamble ends.
        ready_ns: std.atomic.Value(u64),
        /// The steps whose tally the worker closed. The worker stores it after `ready_ns`, and
        /// writes no count of the tally until the main thread stores the next start.
        steps_ended: std.atomic.Value(u32),
        /// The worker's thread has ended.
        done: std.atomic.Value(bool),
        /// Why the loop failed, if it did.
        failure: ?anyerror,

        /// The bytes of the memory of a loop for `connections` clients.
        pub fn loop_bytes(connections: u32) usize {
            const options = loop_options(connections);
            return rotor.Loop.memory_bytes(&options);
        }

        /// The options of a loop that holds each operation of `connections` clients.
        pub fn loop_options(connections: u32) rotor.Loop.Options {
            assert(connections > 0 and connections <= constants.connections_max);
            return .{ .operations = connections * operations_per_turn_max };
        }

        /// Keeps the options and the memory. The worker's own thread starts the loop, in `run`.
        pub fn init(worker: *Self, options: *const Options, memory: Memory) void {
            assert(memory.connections.len > 0 and memory.connections.len <= constants.connections_max);
            assert(memory.in_flight.len == memory.connections.len);
            assert(memory.datagrams.len == if (quic) datagram.group_bytes else 0);
            assert(options.streams > 0 and options.streams <= streams_max);
            assert(options.protocol != .h11 or options.streams <= constants.streams_h11_max);
            // A run whose `-s` allows the narrow clients holds them (decision 2 as amended).
            assert(streams_max == constants.narrow_streams_max or !narrow(options.streams));
            assert(memory.slots.len == memory.connections.len * options.streams);
            assert(options.paths.len > 0 and options.worker < options.workers);
            assert(options.steps.len > 0);
            worker.options = options.*;
            worker.memory = memory;
            worker.addresses = .{options.address};
            assert(memory.rows.len > options.warmup_ns / constants.ns_per_s);
            worker.tally.init(memory.rows);
            worker.local = .{};
            worker.counters = .{};
            worker.phase = .preamble;
            worker.now_ns = 0;
            worker.end_ns = 0;
            worker.submitted = false;
            worker.stamps_due = false;
            worker.preamble_left = 0;
            worker.preamble_start_ns = 0;
            worker.step = 0;
            worker.start_ns = 0;
            worker.drain_end_ns = 0;
            worker.timeout_scan_ns = 0;
            worker.stop_end_ns = 0;
            worker.cpu_start_ns = 0;
            worker.cpu_counted = false;
            worker.opened_at_start = 0;
            worker.opened_after_start = 0;
            worker.ready_ns = .init(0);
            worker.steps_ended = .init(0);
            worker.done = .init(false);
            worker.failure = null;
        }

        /// The worker's thread: the preamble, the plan, the drain and the stop
        /// (`worker_cycle.zig`).
        pub fn run(worker: *Self) void {
            cycle_module.run(worker);
        }
    };
}

test {
    std.testing.refAllDecls(files);
}
