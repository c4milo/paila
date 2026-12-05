//! A test-only server for check 2 of docs/design.md §14: it answers `GET /ok` with 200 and
//! `ok\n`, and stops for a time once a period. `GET /slow` answers the same after it holds the
//! loop's thread for 200 µs, so the server answers 5,000 req/s at most (decision 34). `GET /h11`,
//! `GET /h2` and `GET /h3` answer the
//! same to a request over that version alone, and 505 to another. `POST /grpc` and
//! `POST /grpc-unavailable` answer gRPC calls (decision 31). `GET /` answers as `/ok` does, and
//! `PUT /items` and `POST /items` read the body and answer 200: the README's examples load them,
//! and `tools/readme_check.py` runs each one. It serves h11 and h2 in cleartext on colibri's own
//! loop, and prints `listening on port <port>`.
//!
//!   stall_server [--tls] [--port <port>] [--arrivals <file>] [<stall ms> [<period ms>]]
//!
//! - With `--tls` it serves h11 and h2 over TLS, as ALPN selects, and h3 on the UDP socket of the
//!   same port, under the test-only identity of `tools/testdata/tls/`.
//! - With `--port` it binds that port, and else one that the system chooses. colibri's listener
//!   shares its port, so several servers on one port serve one load on a core each
//!   (docs/performance.md).
//! - With `--arrivals` it keeps the instant and the connection of each request that `ok` answers,
//!   and writes them to the file when SIGTERM or SIGINT ends it (`stall_server_arrivals.zig`).
//!   bench/compare reads them for how late a tool sends, with no capture.
//! - With a stall of 0, the default, it never stops. A stall is a sleep of the loop's own thread
//!   inside a route, so no connection is read or answered while it lasts.
//!
//! This program is developer tooling: paila never links it, so it may read a clock.
const std = @import("std");
const builtin = @import("builtin");
const colibri = @import("colibri");
const stdx = @import("stdx");

const server = colibri.server;
const kept_arrivals = @import("stall_server_arrivals.zig");
const Arrivals = kept_arrivals.Arrivals;

comptime {
    // The program owns the `memset` symbol, and exports stdx's, as paila does (`src/main.zig`).
    if (stdx.platform.memset_applies) @export(&stdx.platform.memset, .{ .name = "memset" });
}

/// The connections the server holds at once, and the requests: 16 on each of 32 h2 connections.
const connections = 128;
const requests = 512;
/// The QUIC connections the server holds at once, with `--tls`.
const quic_connections = 32;
const body = "ok\n";
const ns_per_ms = 1_000_000;
/// A period of a second, when the command line names none.
const period_ms_default = 1_000;
/// The time `/slow` holds the loop's thread for each request.
const slow_ns = 200_000;

/// Ends the server at SIGTERM or SIGINT with its arrivals written. `_exit` runs no handler of the
/// program's end, so it is safe here too.
fn on_end_signal(_: std.posix.SIG) callconv(.c) void {
    arrivals.write_out(&arrivals_kept);
    if (builtin.link_libc) std.c._exit(0) else std.os.linux.exit_group(0);
}

const App = struct {
    io: std.Io,
    /// The instant the server started, and the stall and the period in nanoseconds.
    start_ns: i96,
    stall_ns: i96,
    period_ns: i96,

    /// Sleeps to the end of the stall when the clock is inside one.
    fn stall(state: *const App) void {
        if (state.stall_ns == 0) return;
        const now_ns = std.Io.Clock.awake.now(state.io).toNanoseconds();
        const into_ns = @mod(now_ns - state.start_ns, state.period_ns);
        if (into_ns >= state.stall_ns) return;
        state.io.sleep(.fromNanoseconds(state.stall_ns - into_ns), .awake) catch {};
    }
};

const routes = .{
    .error_handler = on_error,
    .routes = .{
        .{ .get, "/", ok },
        .{ .get, "/ok", ok },
        .{ .get, "/slow", slow },
        .{ .put, "/items", item },
        .{ .post, "/items", item },
        .{ .get, "/h11", h11_alone },
        .{ .get, "/h2", h2_alone },
        .{ .get, "/h3", h3_alone },
        .{ .post, "/post", post_checked },
        .{ .put, "/post", post_checked },
        .{ .post, "/grpc", grpc_call },
        .{ .post, "/grpc-unavailable", grpc_unavailable },
    },
};
/// The bytes of the body and of the headers that `/post` reads.
const post_body_bytes = 4_096;
const post_header_bytes = 1_024;
const Router = server.Router(App, routes, .{ .requests = requests, .response_buffer_bytes = 256, .request_body_bytes = post_body_bytes, .request_header_bytes = post_header_bytes });
const Server = colibri.Server(.{ .tcp_connections = connections, .quic_connections = quic_connections }, .private);

/// The test-only identity: the leaf's certificate and then the CA's, and the leaf's key.
const identity_chain_pem = @embedFile("testdata/tls/identity.chain.pem");
const identity_key_pem = @embedFile("testdata/tls/identity.key.pem");
/// The memory of each connection's TLS session.
var tls_buffer: [server.Config.tls_buffer_len(connections)]u8 = undefined;

var router: Router align(@alignOf(Router)) = undefined;
var http_server: Server align(@alignOf(Server)) = undefined;
var app: App align(@alignOf(App)) = undefined;
var arrivals: Arrivals align(@alignOf(Arrivals)) = .{ .fd = -1, .len = 0, .lost = 0 };
/// The arrivals of `--arrivals`. All zero, so the program's file holds none of it, and a page
/// costs memory when an arrival first lands in it.
var arrivals_kept: [kept_arrivals.arrivals_max]kept_arrivals.Arrival align(@alignOf(kept_arrivals.Arrival)) = @splat(.{ .time_ns = 0, .connection = 0 });

/// What the command line asks for.
const Asked = struct {
    with_tls: bool,
    port: u16,
    /// The file of `--arrivals`, or null.
    arrivals_path: ?[]const u8,
    stall_ms: u32,
    period_ms: u32,

    /// Reads `[--tls] [--port <port>] [--arrivals <file>] [<stall ms> [<period ms>]]`.
    fn read(arguments: *std.process.Args.Iterator) !Asked {
        var asked: Asked = .{ .with_tls = false, .port = 0, .arrivals_path = null, .stall_ms = 0, .period_ms = period_ms_default };
        var next = arguments.next();
        if (next != null and std.mem.eql(u8, next.?, "--tls")) {
            asked.with_tls = true;
            next = arguments.next();
        }
        if (next != null and std.mem.eql(u8, next.?, "--port")) {
            asked.port = try std.fmt.parseInt(u16, arguments.next() orelse return error.PortMissing, 10);
            next = arguments.next();
        }
        if (next != null and std.mem.eql(u8, next.?, "--arrivals")) {
            asked.arrivals_path = arguments.next() orelse return error.ArrivalsFileMissing;
            next = arguments.next();
        }
        if (next) |text| asked.stall_ms = try std.fmt.parseInt(u32, text, 10);
        if (arguments.next()) |text| asked.period_ms = try std.fmt.parseInt(u32, text, 10);
        if (asked.period_ms == 0 or asked.stall_ms >= asked.period_ms) return error.StallNotShorterThanPeriod;
        return asked;
    }
};

pub fn main(init: std.process.Init) !void {
    var arguments = std.process.Args.Iterator.init(init.minimal.args);
    _ = arguments.next();
    const asked = try Asked.read(&arguments);
    const with_tls = asked.with_tls;
    const port = asked.port;
    const stall_ms = asked.stall_ms;
    const period_ms = asked.period_ms;
    app = .{
        .io = init.io,
        .start_ns = std.Io.Clock.awake.now(init.io).toNanoseconds(),
        .stall_ns = @as(i96, stall_ms) * ns_per_ms,
        .period_ns = @as(i96, period_ms) * ns_per_ms,
    };
    router.init();
    const cpu_features: stdx.platform.CpuFeatures = .detect();
    // This thread runs the TLS sessions.
    _ = stdx.platform.set_data_independent_timing(cpu_features, true);
    try http_server.init(&.{
        .host = "127.0.0.1",
        .port = port,
        .identity = if (with_tls) .{ .chain = identity_chain_pem, .key = identity_key_pem } else null,
        .unix_seconds = @intCast(std.Io.Clock.real.now(init.io).toSeconds()),
        .engine = .{ .tls_buffer = if (with_tls) &tls_buffer else &.{}, .cpu_features = cpu_features },
    }, &router, &app);
    defer http_server.deinit();
    if (asked.arrivals_path) |path| try arrivals_start(init.io, path);

    var buffer: [64]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    try out.interface.print("listening on port {d}\n", .{http_server.port()});
    try out.interface.flush();
    // The check ends the server with a signal.
    try http_server.run();
}

/// Opens the file of `--arrivals`, and ends the server through `on_end_signal` from here on.
fn arrivals_start(io: std.Io, path: []const u8) !void {
    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    arrivals.fd = file.handle;
    const action: std.posix.Sigaction = .{ .handler = .{ .handler = on_end_signal }, .mask = std.posix.sigemptyset(), .flags = 0 };
    std.posix.sigaction(.TERM, &action, null);
    std.posix.sigaction(.INT, &action, null);
}

fn ok(state: *App, context: *server.RequestContext, _: *const server.Request, response: *server.Response) !void {
    if (arrivals.fd >= 0) arrivals.keep(&arrivals_kept, std.Io.Clock.awake.now(state.io).toNanoseconds(), @bitCast(context.id().connection));
    state.stall();
    try response.header("content-type", "text/plain");
    try response.body().writeAll(body);
    try response.end();
}

/// Answers as `/ok` does, after it holds the loop's thread for `slow_ns`: it reads the clock
/// until the time passes, so no other request is read or answered in it.
fn slow(state: *App, context: *server.RequestContext, request: *const server.Request, response: *server.Response) !void {
    const end_ns = std.Io.Clock.awake.now(state.io).toNanoseconds() + slow_ns;
    while (std.Io.Clock.awake.now(state.io).toNanoseconds() < end_ns) {}
    return ok(state, context, request, response);
}

/// Reads the body of the README's example, and answers 200.
fn item(_: *App, _: *server.RequestContext, request: *const server.Request, response: *server.Response) !void {
    _ = try request.body.discardRemaining();
    try response.header("content-type", "text/plain");
    try response.body().writeAll(body);
    try response.end();
}

/// What a check posts to `/post`: the header, the content type and the body. The route answers
/// 200 to a request that carries each, with its method in the response's body, and 400 to
/// another.
const post_header = "x-paila";
const post_header_value = "a check";
const post_type = "text/plain";
const post_body = "the body of the check";

fn post_checked(_: *App, _: *server.RequestContext, request: *const server.Request, response: *server.Response) !void {
    var held: [post_body.len + 1]u8 = undefined;
    const marked = request.headers.find(post_header);
    const typed = request.headers.find("content-type");
    const len = try request.body.readSliceShort(&held);
    const carries = marked != null and std.mem.eql(u8, marked.?.value, post_header_value) and
        typed != null and std.mem.eql(u8, typed.?.value, post_type) and std.mem.eql(u8, held[0..len], post_body);
    if (!carries) response.status = .bad_request;
    try response.header("content-type", "text/plain");
    try response.body().writeAll(request.method);
    try response.end();
}

/// The major version of h11, of h2 and of h3 (RFC 9112 §2.3, RFC 9113 §8.3.1, RFC 9114 §4.3.1).
const h11_major = 1;
const h2_major = 2;
const h3_major = 3;

/// Answers as `/ok` does to a request over h11, and 505 to one over another version, so a check
/// sees which version its client spoke.
fn h11_alone(state: *App, context: *server.RequestContext, request: *const server.Request, response: *server.Response) !void {
    if (request.version.major != h11_major) return other_version(response);
    return ok(state, context, request, response);
}

/// The same for h2.
fn h2_alone(state: *App, context: *server.RequestContext, request: *const server.Request, response: *server.Response) !void {
    if (request.version.major != h2_major) return other_version(response);
    return ok(state, context, request, response);
}

/// The same for h3.
fn h3_alone(state: *App, context: *server.RequestContext, request: *const server.Request, response: *server.Response) !void {
    if (request.version.major != h3_major) return other_version(response);
    return ok(state, context, request, response);
}

fn other_version(response: *server.Response) !void {
    response.status = .http_version_not_supported;
    try response.end();
}

/// The bytes before a gRPC message: its Compressed-Flag and its Message-Length (gRPC's "gRPC over
/// HTTP2", "Requests", Length-Prefixed-Message), and the longest message `/grpc` reads.
const grpc_prefix_bytes = 5;
const grpc_message_bytes_max = 64;
/// One empty message, the answer of `/grpc`.
const grpc_empty_message = [_]u8{0} ** grpc_prefix_bytes;

/// Answers a gRPC call with one empty message and, in its trailers, grpc-status 0 when the call
/// was one, and 3, INVALID_ARGUMENT, when it was not (gRPC's "gRPC over HTTP2", "Responses"). A
/// call is a POST of a content type that starts with `application/grpc`, with `te: trailers`,
/// whose body is one Length-Prefixed-Message (its "Requests").
fn grpc_call(_: *App, _: *server.RequestContext, request: *const server.Request, response: *server.Response) !void {
    var held: [grpc_prefix_bytes + grpc_message_bytes_max]u8 = undefined;
    const len = try request.body.readSliceShort(&held);
    const typed = request.headers.find("content-type");
    const te = request.headers.find("te");
    const framed = len >= grpc_prefix_bytes and held[0] == 0 and
        std.mem.readInt(u32, held[1..grpc_prefix_bytes], .big) == len - grpc_prefix_bytes;
    const call = framed and typed != null and std.mem.startsWith(u8, typed.?.value, "application/grpc") and
        te != null and std.mem.eql(u8, te.?.value, "trailers");
    try response.header("content-type", "application/grpc");
    try response.body().writeAll(&grpc_empty_message);
    try response.trailers(&.{.{ .name = "grpc-status", .value = if (call) "0" else "3" }});
}

/// Answers with grpc-status 14, UNAVAILABLE, in its head alone: a Trailers-Only response (gRPC's
/// "gRPC over HTTP2", "Responses").
fn grpc_unavailable(_: *App, _: *server.RequestContext, _: *const server.Request, response: *server.Response) !void {
    try response.header("content-type", "application/grpc");
    try response.header("grpc-status", "14");
    try response.end();
}

fn on_error(_: *App, _: *server.RequestContext, _: *const server.Request, _: anyerror, response: *server.Response) void {
    response.status = .internal_server_error;
}
