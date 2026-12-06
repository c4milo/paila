//! What each request carries beside its URL (docs/design.md §10, decision 24): the method of
//! `-X`, the headers of `-H` and `--content-type`, and the body of `--body`. Each function is pure.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const arguments = @import("arguments.zig");

const ParseError = arguments.ParseError;
const Options = arguments.Options;

/// The names of the headers that colibri's client writes itself and refuses from a program
/// (colibri 0.26.5, `client/connection/connection_request.zig`): the authority, the content's
/// length, and the fields of one connection (RFC 9113 §8.2.2).
const reserved_names = [_][]const u8{
    "host", "content-length", "connection", "proxy-connection", "keep-alive", "transfer-encoding", "upgrade", "trailer",
};

/// The method colibri's client refuses: a tunnel is no request and response (RFC 9110 §9.3.6).
const tunnel_method = "CONNECT";

/// `-X <method>`: a token (RFC 9110 §9.1), as the request line writes it.
pub fn method_of(value: []const u8) ParseError![]const u8 {
    if (value.len == 0 or value.len > constants.method_bytes_max) return error.InvalidMethod;
    for (value) |byte| {
        if (!token_byte(byte)) return error.InvalidMethod;
    }
    if (std.mem.eql(u8, value, tunnel_method)) return error.InvalidMethod;
    return value;
}

/// `-H "name: value"`: adds one header. The name is a token, kept in lowercase, as h2 and h3
/// write it (RFC 9113 §8.2). The value loses the spaces and tabs around it (RFC 9110 §5.5).
pub fn add_header(options: *Options, text: []const u8) ParseError!void {
    const colon = std.mem.indexOfScalar(u8, text, ':') orelse return error.InvalidHeader;
    try add_named(options, text[0..colon], std.mem.trim(u8, text[colon + 1 ..], " \t"));
}

/// `--content-type <type>`: the header `content-type`.
pub fn add_content_type(options: *Options, value: []const u8) ParseError!void {
    if (value.len == 0) return error.InvalidHeader;
    try add_named(options, "content-type", value);
}

fn add_named(options: *Options, name: []const u8, value: []const u8) ParseError!void {
    if (options.headers_count == constants.headers_max) return error.TooManyHeaders;
    if (name.len == 0 or name.len > constants.header_name_bytes_max) return error.InvalidHeader;
    const index = options.headers_count;
    for (name, options.header_names[index][0..name.len]) |byte, *kept| {
        // RFC 9110 §5.1: a field name is a token.
        if (!token_byte(byte)) return error.InvalidHeader;
        kept.* = std.ascii.toLower(byte);
    }
    for (value) |byte| {
        // RFC 9110 §5.5: a field value holds no CR, LF or NUL, and no other control but a tab.
        if ((byte < ' ' and byte != '\t') or byte == delete) return error.InvalidHeader;
    }
    for (reserved_names) |reserved| {
        if (std.mem.eql(u8, options.header_names[index][0..name.len], reserved)) return error.ReservedHeader;
    }
    options.header_name_lens[index] = @intCast(name.len);
    options.header_values[index] = value;
    options.headers_count += 1;
    assert(options.headers_count <= constants.headers_max);
}

/// The content type of a gRPC call, and the start of each other one that gRPC names (gRPC's
/// "gRPC over HTTP2", "Requests", Content-Type).
const grpc_content_type = "application/grpc";
const grpc_method = "POST";

/// The checks of `--grpc` (decision 31), once each flag is read. A call with no content type
/// gets `application/grpc`.
pub fn require_grpc(options: *Options) ParseError!void {
    if (!options.grpc) return;
    // gRPC's "gRPC over HTTP2", "Outline": gRPC runs over HTTP/2 framing, which h3 also carries.
    if (options.protocol == .h11) return error.GrpcOverH11;
    // gRPC's "gRPC over HTTP2", "Requests": the method of a call is POST.
    if (options.method) |method| if (!std.mem.eql(u8, method, grpc_method)) return error.GrpcMethod;
    for (0..options.headers_count) |index| {
        if (!std.mem.eql(u8, options.header_name(index), "content-type")) continue;
        // gRPC's "Requests": Content-Type is "application/grpc" [("+proto" / "+json" / {custom})].
        if (!std.mem.startsWith(u8, options.header_value(index), grpc_content_type)) return error.GrpcContentType;
        return;
    }
    try add_named(options, "content-type", grpc_content_type);
}

/// The DEL control (RFC 9110 §5.5), which no field value holds.
const delete = 0x7f;

/// RFC 9110 §5.6.2: a `tchar`, the bytes of a token.
fn token_byte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", byte) != null;
}

const testing = std.testing;

test "decision 24: a method is a token, and no CONNECT" {
    try testing.expectEqualStrings("POST", try method_of("POST"));
    try testing.expectEqualStrings("M-SEARCH", try method_of("M-SEARCH"));
    for ([_][]const u8{ "", "PO ST", "POST\r", "GET/", "CONNECT", "A" ** (constants.method_bytes_max + 1) }) |bad| {
        try testing.expectError(error.InvalidMethod, method_of(bad));
    }
    try testing.expectEqualStrings("A" ** constants.method_bytes_max, try method_of("A" ** constants.method_bytes_max));
}

test "decision 24: a header's name is kept in lowercase, and its value with no space around it" {
    var options: Options = .{};
    try add_header(&options, "X-Paila:  check \t");
    try add_header(&options, "accept:");
    try add_content_type(&options, "text/plain");
    try testing.expectEqual(3, options.headers_count);
    try testing.expectEqualStrings("x-paila", options.header_name(0));
    try testing.expectEqualStrings("check", options.header_value(0));
    try testing.expectEqualStrings("accept", options.header_name(1));
    try testing.expectEqualStrings("", options.header_value(1));
    try testing.expectEqualStrings("content-type", options.header_name(2));
    try testing.expectEqualStrings("text/plain", options.header_value(2));
}

test "decision 24: a header with no colon, a name that is no token or a control in its value is refused" {
    for ([_][]const u8{ "no colon", ": value", "na me: v", "name : v", "name: a\r\nb", "name: a\x00b", "name: a\x7fb", "n" ** (constants.header_name_bytes_max + 1) ++ ": v" }) |bad| {
        var options: Options = .{};
        try testing.expectError(error.InvalidHeader, add_header(&options, bad));
        try testing.expectEqual(0, options.headers_count);
    }
    var options: Options = .{};
    try add_header(&options, "n" ** constants.header_name_bytes_max ++ ": a\tb");
    try testing.expectError(error.InvalidHeader, add_content_type(&options, ""));
}

test "decision 24: a header that the client writes itself is refused, in any case of letters" {
    for ([_][]const u8{ "Host: h", "content-length: 3", "Connection: close", "transfer-encoding: chunked", "UPGRADE: x", "trailer: t", "keep-alive: 1", "proxy-connection: x" }) |reserved| {
        var options: Options = .{};
        try testing.expectError(error.ReservedHeader, add_header(&options, reserved));
    }
}

test "decision 24: a run holds 16 headers, and refuses one more" {
    var options: Options = .{};
    for (0..constants.headers_max) |_| try add_header(&options, "x-one: 1");
    try testing.expectError(error.TooManyHeaders, add_header(&options, "x-one: 1"));
    try testing.expectError(error.TooManyHeaders, add_content_type(&options, "a/b"));
}

test "decision 31: --grpc speaks h2 unless h3 is named, and refuses h11" {
    var refusal: arguments.Refusal = .{};
    const base = [_][]const u8{ "-r", "1", "-d", "1s", "-c", "1", "--grpc", "http://h/s.Service/Call" };
    const plain = try arguments.parse(&base, &refusal);
    try testing.expect(plain.grpc);
    try testing.expectEqual(arguments.Protocol.h2, plain.protocol);
    try testing.expectEqualStrings("POST", plain.method_named());
    try testing.expectEqual(1, plain.headers_count);
    try testing.expectEqualStrings("content-type", plain.header_name(0));
    try testing.expectEqualStrings("application/grpc", plain.header_value(0));
    try testing.expectEqual(arguments.Protocol.h3, (try arguments.parse(&(base ++ .{ "--http-version", "3" }), &refusal)).protocol);
    try testing.expectError(error.GrpcOverH11, arguments.parse(&(base ++ .{ "--http-version", "1.1" }), &refusal));
    const none = try arguments.parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "http://h/" }, &refusal);
    try testing.expect(!none.grpc and none.protocol == .h11 and none.headers_count == 0);
}

test "decision 31: a gRPC call is a POST of a gRPC content type" {
    var refusal: arguments.Refusal = .{};
    const base = [_][]const u8{ "-r", "1", "-d", "1s", "-c", "1", "--grpc", "http://h/s.Service/Call" };
    const typed = try arguments.parse(&(base ++ .{ "-X", "POST", "--content-type", "application/grpc+proto" }), &refusal);
    try testing.expectEqual(1, typed.headers_count);
    try testing.expectEqualStrings("application/grpc+proto", typed.header_value(0));
    try testing.expectError(error.GrpcMethod, arguments.parse(&(base ++ .{ "-X", "GET" }), &refusal));
    try testing.expectError(error.GrpcContentType, arguments.parse(&(base ++ .{ "--content-type", "application/json" }), &refusal));
    // The content type it adds counts among the 16 headers.
    const full = [_][]const u8{ "-H", "x-a: 1" } ** constants.headers_max;
    try testing.expectError(error.TooManyHeaders, arguments.parse(&(base ++ full), &refusal));
    try testing.expectError(error.UnknownFlag, arguments.parse(&(base ++ .{"--grpc=1"}), &refusal));
}
