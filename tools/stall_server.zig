//! A test-only server for check 2 of docs/design.md §14: it answers `GET /ok` with 200 and
//! `ok\n`, and stops for a time once a period. It serves h11 in cleartext on colibri's own loop,
//! binds a port that the system chooses, and prints `listening on port <port>`.
//!
//!   stall_server [<stall ms> [<period ms>]]
//!
//! With a stall of 0, the default, it never stops. A stall is a sleep of the loop's own thread
//! inside a route, so no connection is read or answered while it lasts. This program is
//! developer tooling: paila never links it, so it may read a clock.
const std = @import("std");
const colibri = @import("colibri");
const stdx = @import("stdx");

const server = colibri.server;

comptime {
    // The program owns the `memset` symbol, and exports stdx's, as paila does (`src/paila/paila.zig`).
    if (stdx.platform.memset_applies) @export(&stdx.platform.memset, .{ .name = "memset" });
}

/// The connections the server holds at once.
const connections = 64;
const body = "ok\n";
const ns_per_ms = 1_000_000;
/// A period of a second, when the command line names none.
const period_ms_default = 1_000;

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
        .{ .get, "/ok", ok },
    },
};
const Router = server.Router(App, routes, .{ .requests = connections, .response_buffer_bytes = 256, .request_body_bytes = 0, .request_header_bytes = 0 });
const Server = colibri.Server(.{ .tcp_connections = connections, .quic_connections = 0 }, .private);

var router: Router align(@alignOf(Router)) = undefined;
var http_server: Server align(@alignOf(Server)) = undefined;
var app: App align(@alignOf(App)) = undefined;

pub fn main(init: std.process.Init) !void {
    var arguments = std.process.Args.Iterator.init(init.minimal.args);
    _ = arguments.next();
    const stall_ms = if (arguments.next()) |text| try std.fmt.parseInt(u32, text, 10) else 0;
    const period_ms = if (arguments.next()) |text| try std.fmt.parseInt(u32, text, 10) else period_ms_default;
    if (period_ms == 0 or stall_ms >= period_ms) return error.StallNotShorterThanPeriod;
    app = .{
        .io = init.io,
        .start_ns = std.Io.Clock.awake.now(init.io).toNanoseconds(),
        .stall_ns = @as(i96, stall_ms) * ns_per_ms,
        .period_ns = @as(i96, period_ms) * ns_per_ms,
    };
    router.init();
    try http_server.init(&.{
        .host = "127.0.0.1",
        .port = 0,
        .unix_seconds = @intCast(std.Io.Clock.real.now(init.io).toSeconds()),
        .engine = .{ .cpu_features = .detect() },
    }, &router, &app);
    defer http_server.deinit();

    var buffer: [64]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    try out.interface.print("listening on port {d}\n", .{http_server.port()});
    try out.interface.flush();
    // The check ends the server with a signal.
    try http_server.run();
}

fn ok(state: *App, _: *server.RequestContext, _: *const server.Request, response: *server.Response) !void {
    state.stall();
    try response.header("content-type", "text/plain");
    try response.body().writeAll(body);
    try response.end();
}

fn on_error(_: *App, _: *server.RequestContext, _: *const server.Request, _: anyerror, response: *server.Response) void {
    response.status = .internal_server_error;
}
