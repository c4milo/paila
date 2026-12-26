//! What each request carries beside its URL (docs/decisions.md, decision 24): the headers of
//! `-H` and `--content-type` as colibri's client takes them, and the body of `--body` or of
//! `--body-file`'s file, which `--grpc` frames as one gRPC message (decision 31). The main thread
//! makes them once, in memory that stays in place while the run lasts.
const std = @import("std");
const arguments = @import("arguments");
const worker = @import("worker");
const constants = @import("constants.zig");
const memory = @import("memory.zig");

const Writer = std.Io.Writer;

pub const Parts = struct {
    headers: []const worker.Header,
    body: []const u8,
};

/// The headers and the body of `options`, or null once it has printed why a body's file cannot
/// serve.
pub fn make(io: std.Io, options: *const arguments.Options, err: *Writer) !?Parts {
    const headers = try memory.slice(worker.Header, options.headers_count);
    for (headers, 0..) |*header, index| header.* = .{ .name = options.header_name(index), .value = options.header_value(index) };
    const message = (try body_of(io, options, err)) orelse return null;
    if (!options.grpc) return .{ .headers = headers, .body = message };
    const framed = try memory.slice(u8, grpc_prefix_bytes + message.len);
    frame(framed, message);
    return .{ .headers = headers, .body = framed };
}

/// The bytes of `--body`, or of `--body-file`'s file, or none.
fn body_of(io: std.Io, options: *const arguments.Options, err: *Writer) !?[]const u8 {
    const path = options.body_file orelse return options.body orelse "";
    // One byte more than a body may hold, so a file that fills the buffer is too long.
    const buffer = try memory.slice(u8, constants.body_bytes_max + 1);
    const bytes = std.Io.Dir.cwd().readFile(io, path, buffer) catch |failure| {
        try err.print("paila: --body-file {s}: {t}\n", .{ path, failure });
        return null;
    };
    if (bytes.len == buffer.len) {
        try err.print("paila: --body-file {s}: the file holds over {d} bytes\n", .{ path, constants.body_bytes_max });
        return null;
    }
    return bytes;
}

/// The bytes before a gRPC message: its Compressed-Flag and its Message-Length (gRPC's "gRPC over
/// HTTP2", "Requests", Length-Prefixed-Message).
pub const grpc_prefix_bytes = 1 + @sizeOf(u32);

/// Writes `message` into `framed` as one Length-Prefixed-Message: a Compressed-Flag of 0, since
/// the tool sends the message as the person gave it, and the message's length, most significant
/// byte first.
fn frame(framed: []u8, message: []const u8) void {
    std.debug.assert(framed.len == grpc_prefix_bytes + message.len);
    framed[0] = 0;
    std.mem.writeInt(u32, framed[1..grpc_prefix_bytes], @intCast(message.len), .big);
    @memcpy(framed[grpc_prefix_bytes..], message);
}

test "decision 24: the headers are the options', and the body is the one of --body" {
    var refusal: arguments.Refusal = .{};
    const options = try arguments.parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "-H", "X-A: 1", "--content-type", "a/b", "--body", "payload", "http://h/" }, &refusal);
    var buffer: [64]u8 = undefined;
    var err: Writer = .fixed(&buffer);
    const parts = (try make(std.testing.io, &options, &err)).?;
    try std.testing.expectEqual(2, parts.headers.len);
    try std.testing.expectEqualStrings("x-a", parts.headers[0].name);
    try std.testing.expectEqualStrings("1", parts.headers[0].value);
    try std.testing.expectEqualStrings("content-type", parts.headers[1].name);
    try std.testing.expectEqualStrings("payload", parts.body);
    const plain = try arguments.parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "http://h/" }, &refusal);
    const none = (try make(std.testing.io, &plain, &err)).?;
    try std.testing.expectEqual(0, none.headers.len);
    try std.testing.expectEqualStrings("", none.body);
}

test "decision 24: a body's file that cannot be read stops the run with its name" {
    var refusal: arguments.Refusal = .{};
    const options = try arguments.parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "--body-file", "/no/such/body", "http://h/" }, &refusal);
    var buffer: [128]u8 = undefined;
    var err: Writer = .fixed(&buffer);
    try std.testing.expectEqual(null, try make(std.testing.io, &options, &err));
    try std.testing.expect(std.mem.startsWith(u8, err.buffered(), "paila: --body-file /no/such/body: "));
}

test "decision 31: --grpc frames the body as one gRPC message, and no body as an empty one" {
    var refusal: arguments.Refusal = .{};
    var buffer: [64]u8 = undefined;
    var err: Writer = .fixed(&buffer);
    const options = try arguments.parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "--grpc", "--body", "\x0a\x05hello", "http://h/s.S/M" }, &refusal);
    const parts = (try make(std.testing.io, &options, &err)).?;
    try std.testing.expectEqualSlices(u8, "\x00\x00\x00\x00\x07\x0a\x05hello", parts.body);
    try std.testing.expectEqualStrings("application/grpc", parts.headers[0].value);
    const empty = try arguments.parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "--grpc", "http://h/s.S/M" }, &refusal);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 0 }, (try make(std.testing.io, &empty, &err)).?.body);
    // A message of 256 bytes or more fills the length's lower bytes in order.
    var long: [300]u8 = @splat('a');
    var framed: [grpc_prefix_bytes + long.len]u8 = undefined;
    frame(&framed, &long);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 1, 44 }, framed[0..grpc_prefix_bytes]);
}
