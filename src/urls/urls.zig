//! The URLs of a run (docs/design.md §10). `parse` reads the bytes of the URL file, one URL a
//! line, into one origin and the path of each URL. Each URL names the same scheme, host and
//! port, since a run loads one server. The paths are slices of the bytes, which the caller keeps
//! in place. The module reads no file: the program reads the file and passes its bytes.
const std = @import("std");
const assert = std.debug.assert;

pub const constants = @import("constants.zig");

pub const Scheme = enum { http, https };

/// What a URL's host is: an address the tool connects to as written, or a name that the program
/// resolves once, at the start (decision 9).
pub const HostKind = enum { ipv4, ipv6, name };

pub const Origin = struct {
    scheme: Scheme,
    /// The host as the URL writes it, without the brackets of an IPv6 address.
    host: []const u8,
    host_kind: HostKind,
    port: u16,
    /// The host and the port as the URL writes them: the Host line of h11, and `:authority`.
    authority: []const u8,

    fn same(origin: *const Origin, other: *const Origin) bool {
        if (origin.scheme != other.scheme or origin.port != other.port) return false;
        return std.ascii.eqlIgnoreCase(origin.host, other.host);
    }
};

pub const Parsed = struct {
    origin: Origin,
    /// The path of each URL with its query, in the order of the file.
    paths: []const []const u8,
};

pub const ParseError = error{
    NoUrl,
    TooManyUrls,
    UrlTooLong,
    UnknownScheme,
    InvalidUrl,
    InvalidHost,
    InvalidPort,
    DifferentOrigin,
};

/// What `parse` refused: the line of the file, from 1, or 0 for an error that names no line.
pub const Refusal = struct {
    line: u32 = 0,
};

/// The sentence the program prints for `err`.
pub fn message(err: ParseError) []const u8 {
    return switch (err) {
        error.NoUrl => "the file holds no URL",
        error.TooManyUrls => "the file holds more URLs than a run takes",
        error.UrlTooLong => "the URL is longer than a run takes",
        error.UnknownScheme => "the URL starts with neither http:// nor https://",
        error.InvalidUrl => "the URL holds a fragment, a user name, a space or a byte that is not visible ASCII",
        error.InvalidHost => "the host is neither an IP address nor a host name",
        error.InvalidPort => "the port is not a number from 1 to 65535",
        error.DifferentOrigin => "the URL names another scheme, host or port than the first URL",
    };
}

/// Reads `bytes`, the URL file. `paths` is the caller's storage for one path a URL, and the result's
/// paths are its first entries. An empty line is skipped.
pub fn parse(bytes: []const u8, paths: [][]const u8, refusal: *Refusal) ParseError!Parsed {
    assert(paths.len > 0 and paths.len <= constants.urls_max);
    refusal.* = .{};
    var origin: ?Origin = null;
    var count: u32 = 0;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        refusal.line += 1;
        const text = std.mem.trim(u8, line, " \t\r");
        if (text.len == 0) continue;
        if (count == paths.len) return error.TooManyUrls;
        const url = try parse_url(text);
        if (origin) |*first| {
            if (!first.same(&url.origin)) return error.DifferentOrigin;
        } else origin = url.origin;
        paths[count] = url.path;
        count += 1;
    }
    refusal.line = 0;
    return .{ .origin = origin orelse return error.NoUrl, .paths = paths[0..count] };
}

const Url = struct { origin: Origin, path: []const u8 };

const scheme_http = "http://";
const scheme_https = "https://";

fn parse_url(text: []const u8) ParseError!Url {
    if (text.len > constants.url_bytes_max) return error.UrlTooLong;
    for (text) |byte| {
        // RFC 3986 §3.5: a client sends no fragment, so a URL with one is refused, not cut.
        if (!std.ascii.isPrint(byte) or byte == ' ' or byte == '#') return error.InvalidUrl;
    }
    var scheme: Scheme = .http;
    var rest = text;
    if (std.mem.startsWith(u8, text, scheme_https)) {
        scheme = .https;
        rest = text[scheme_https.len..];
    } else if (std.mem.startsWith(u8, text, scheme_http)) {
        rest = text[scheme_http.len..];
    } else return error.UnknownScheme;
    const authority_len = std.mem.findAny(u8, rest, "/?") orelse rest.len;
    const authority = rest[0..authority_len];
    // RFC 9110 §4.2.4: a client does not send user information.
    if (std.mem.findScalar(u8, authority, '@') != null) return error.InvalidUrl;
    var origin = try parse_authority(authority, scheme);
    origin.scheme = scheme;
    const path = rest[authority_len..];
    // RFC 9112 §3.2.1: an empty path is sent as "/". A query with no path has no bytes to hold
    // that "/", so the URL writes it.
    if (path.len == 0) return .{ .origin = origin, .path = "/" };
    if (path[0] != '/') return error.InvalidUrl;
    return .{ .origin = origin, .path = path };
}

/// The host and the port of `authority`. The caller sets the scheme.
fn parse_authority(authority: []const u8, scheme: Scheme) ParseError!Origin {
    var host = authority;
    var port_text: ?[]const u8 = null;
    var kind: HostKind = .name;
    if (authority.len > 0 and authority[0] == '[') {
        // RFC 3986 §3.2.2: an IPv6 address is written in brackets.
        const close = std.mem.findScalar(u8, authority, ']') orelse return error.InvalidHost;
        host = authority[1..close];
        kind = .ipv6;
        const after = authority[close + 1 ..];
        if (after.len > 0) {
            if (after[0] != ':') return error.InvalidHost;
            port_text = after[1..];
        }
    } else if (std.mem.findScalarLast(u8, authority, ':')) |colon| {
        host = authority[0..colon];
        port_text = authority[colon + 1 ..];
    }
    if (kind == .ipv6) try check_ipv6(host) else kind = try host_kind_of(host);
    const default_port: u16 = if (scheme == .https) constants.port_https else constants.port_http;
    const port = if (port_text) |text| try parse_port(text) else default_port;
    return .{ .scheme = scheme, .host = host, .host_kind = kind, .port = port, .authority = authority };
}

/// The base of a port and of each part of an IPv4 address.
const decimal = 10;

fn parse_port(text: []const u8) ParseError!u16 {
    if (text.len == 0) return error.InvalidPort;
    for (text) |byte| {
        if (!std.ascii.isDigit(byte)) return error.InvalidPort;
    }
    const port = std.fmt.parseInt(u16, text, decimal) catch return error.InvalidPort;
    if (port == 0) return error.InvalidPort;
    return port;
}

/// The bytes of an IPv6 address are hex digits, colons, and the dots of an IPv4 tail. The
/// program converts the address, and refuses one these bytes do not form.
fn check_ipv6(host: []const u8) ParseError!void {
    if (host.len == 0) return error.InvalidHost;
    for (host) |byte| {
        if (!std.ascii.isHex(byte) and byte != ':' and byte != '.') return error.InvalidHost;
    }
    if (std.mem.findScalar(u8, host, ':') == null) return error.InvalidHost;
}

/// Whether `host` is an IPv4 address or a name, or neither.
fn host_kind_of(host: []const u8) ParseError!HostKind {
    if (host.len == 0 or host.len > constants.host_name_bytes_max) return error.InvalidHost;
    var numeric = true;
    for (host) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '-' and byte != '.' and byte != '_') return error.InvalidHost;
        if (!std.ascii.isDigit(byte) and byte != '.') numeric = false;
    }
    if (numeric) {
        try check_ipv4(host);
        return .ipv4;
    }
    // A name has no empty label: no dot first, and no two dots in a row. One last dot is the
    // root, which a name may end with.
    if (host[0] == '.' or std.mem.find(u8, host, "..") != null) return error.InvalidHost;
    return .name;
}

/// Four decimal parts, each 255 at most.
fn check_ipv4(host: []const u8) ParseError!void {
    var parts: u32 = 0;
    var texts = std.mem.splitScalar(u8, host, '.');
    while (texts.next()) |text| {
        parts += 1;
        const part = std.fmt.parseInt(u32, text, decimal) catch return error.InvalidHost;
        if (part > constants.ipv4_part_max) return error.InvalidHost;
    }
    if (parts != constants.ipv4_parts) return error.InvalidHost;
}

const testing = std.testing;

/// The storage for paths that `expect_error` gives a parse.
const test_paths_len = 8;

fn expect_error(expected: ParseError, line: u32, bytes: []const u8) !void {
    var paths: [test_paths_len][]const u8 = undefined;
    var refusal: Refusal = .{};
    try testing.expectError(expected, parse(bytes, &paths, &refusal));
    try testing.expectEqual(line, refusal.line);
}

test "design §10: the URL file of bench/run_latency.sh gives one origin and each path" {
    var paths: [8][]const u8 = undefined;
    var refusal: Refusal = .{};
    const parsed = try parse(
        \\http://127.0.0.1:18491/events
        \\http://127.0.0.1:18491/repos/v1/v1/issues?state=open
        \\
        \\http://127.0.0.1:18491/user
        \\
    , &paths, &refusal);
    try testing.expectEqual(Scheme.http, parsed.origin.scheme);
    try testing.expectEqualStrings("127.0.0.1", parsed.origin.host);
    try testing.expectEqual(HostKind.ipv4, parsed.origin.host_kind);
    try testing.expectEqual(18491, parsed.origin.port);
    try testing.expectEqualStrings("127.0.0.1:18491", parsed.origin.authority);
    try testing.expectEqual(3, parsed.paths.len);
    try testing.expectEqualStrings("/events", parsed.paths[0]);
    try testing.expectEqualStrings("/repos/v1/v1/issues?state=open", parsed.paths[1]);
    try testing.expectEqualStrings("/user", parsed.paths[2]);
}

test "design §10: a URL with no port takes its scheme's, and one with no path takes /" {
    var paths: [8][]const u8 = undefined;
    var refusal: Refusal = .{};
    const plain = try parse("http://example.test", &paths, &refusal);
    try testing.expectEqual(80, plain.origin.port);
    try testing.expectEqual(HostKind.name, plain.origin.host_kind);
    try testing.expectEqualStrings("/", plain.paths[0]);
    try testing.expectEqualStrings("example.test", plain.origin.authority);
    const secure = try parse("  https://Example.test/a\r\nhttps://example.TEST:443/b\r\n", &paths, &refusal);
    try testing.expectEqual(Scheme.https, secure.origin.scheme);
    try testing.expectEqual(443, secure.origin.port);
    try testing.expectEqualStrings("/b", secure.paths[1]);
}

test "design §10: an IPv6 address is written in brackets" {
    var paths: [8][]const u8 = undefined;
    var refusal: Refusal = .{};
    const parsed = try parse("https://[::1]:8443/x\nhttps://[::1]:8443/\n", &paths, &refusal);
    try testing.expectEqual(HostKind.ipv6, parsed.origin.host_kind);
    try testing.expectEqualStrings("::1", parsed.origin.host);
    try testing.expectEqual(8443, parsed.origin.port);
    try testing.expectEqualStrings("[::1]:8443", parsed.origin.authority);
    try testing.expectEqual(443, (try parse("https://[2001:db8::1]/", &paths, &refusal)).origin.port);
    try expect_error(error.InvalidHost, 1, "http://[::1/");
    try expect_error(error.InvalidHost, 1, "http://[::1]x/");
    try expect_error(error.InvalidHost, 1, "http://[]/");
    try expect_error(error.InvalidHost, 1, "http://[1234]/");
    try expect_error(error.InvalidHost, 1, "http://[::g]/");
}

test "design §10: each URL names the first URL's scheme, host and port" {
    try expect_error(error.DifferentOrigin, 2, "http://127.0.0.1:1/a\nhttp://127.0.0.1:2/b\n");
    try expect_error(error.DifferentOrigin, 2, "http://127.0.0.1/a\nhttp://127.0.0.2/b\n");
    try expect_error(error.DifferentOrigin, 3, "http://a.test/\n\nhttps://a.test:80/\n");
}

test "design §10: a host is an IPv4 address, an IPv6 address or a name" {
    var paths: [8][]const u8 = undefined;
    var refusal: Refusal = .{};
    try testing.expectEqual(HostKind.ipv4, (try parse("http://255.255.255.255/", &paths, &refusal)).origin.host_kind);
    try testing.expectEqual(HostKind.name, (try parse("http://a-b_c.test./", &paths, &refusal)).origin.host_kind);
    try testing.expectEqual(HostKind.name, (try parse("http://1.2.3.x/", &paths, &refusal)).origin.host_kind);
    try expect_error(error.InvalidHost, 1, "http://256.1.1.1/");
    try expect_error(error.InvalidHost, 1, "http://1.2.3/");
    try expect_error(error.InvalidHost, 1, "http://1.2.3.4.5/");
    try expect_error(error.InvalidHost, 1, "http://1..2.3/");
    try expect_error(error.InvalidHost, 1, "http:///path");
    try expect_error(error.InvalidHost, 1, "http://.a.test/");
    try expect_error(error.InvalidHost, 1, "http://a..test/");
    try expect_error(error.InvalidHost, 1, "http://a!b.test/");
    try expect_error(error.InvalidHost, 1, "http://" ++ "a" ** 254 ++ "/");
    try testing.expectEqual(HostKind.name, (try parse("http://" ++ "a" ** 253 ++ "/", &paths, &refusal)).origin.host_kind);
}

test "design §10: a port is a number from 1 to 65535" {
    var paths: [8][]const u8 = undefined;
    var refusal: Refusal = .{};
    try testing.expectEqual(65535, (try parse("http://127.0.0.1:65535/", &paths, &refusal)).origin.port);
    try testing.expectEqual(1, (try parse("http://127.0.0.1:1/", &paths, &refusal)).origin.port);
    try expect_error(error.InvalidPort, 1, "http://127.0.0.1:65536/");
    try expect_error(error.InvalidPort, 1, "http://127.0.0.1:0/");
    try expect_error(error.InvalidPort, 1, "http://127.0.0.1:/");
    try expect_error(error.InvalidPort, 1, "http://127.0.0.1:8a/");
    try expect_error(error.InvalidPort, 1, "http://[::1]:/");
}

test "design §10: a fragment, a user name, a space, a query with no path and another scheme are refused" {
    try expect_error(error.InvalidUrl, 1, "http://127.0.0.1/a#b");
    try expect_error(error.InvalidUrl, 1, "http://user@127.0.0.1/");
    try expect_error(error.InvalidUrl, 2, "http://127.0.0.1/\nhttp://127.0.0.1/a b\n");
    try expect_error(error.InvalidUrl, 1, "http://127.0.0.1/\x7f");
    try expect_error(error.InvalidUrl, 1, "http://127.0.0.1?x=1");
    try expect_error(error.UnknownScheme, 1, "ftp://127.0.0.1/");
    try expect_error(error.UnknownScheme, 1, "127.0.0.1/");
    try expect_error(error.UnknownScheme, 1, "HTTP://127.0.0.1/");
    // An "@" in the path is not a user name.
    var paths: [8][]const u8 = undefined;
    var refusal: Refusal = .{};
    try testing.expectEqualStrings("/a@b", (try parse("http://127.0.0.1/a@b", &paths, &refusal)).paths[0]);
}

test "design §12: a file holds a URL, as many as the caller has room for, each 2,048 bytes at most" {
    try expect_error(error.NoUrl, 0, "");
    try expect_error(error.NoUrl, 0, "\n  \n\r\n");
    var paths: [2][]const u8 = undefined;
    var refusal: Refusal = .{};
    try testing.expectEqual(2, (try parse("http://h/1\nhttp://h/2\n", &paths, &refusal)).paths.len);
    try testing.expectError(error.TooManyUrls, parse("http://h/1\nhttp://h/2\nhttp://h/3\n", &paths, &refusal));
    try testing.expectEqual(3, refusal.line);
    const prefix = "http://h/";
    const longest = prefix ++ "a" ** (constants.url_bytes_max - prefix.len);
    try testing.expectEqual(constants.url_bytes_max - prefix.len + 1, (try parse(longest, &paths, &refusal)).paths[0].len);
    try testing.expectError(error.UrlTooLong, parse(longest ++ "a", &paths, &refusal));
}

test "each error has a sentence of its own" {
    const errors = @typeInfo(ParseError).error_set.?;
    inline for (errors, 0..) |first, index| {
        const text = message(@field(ParseError, first.name));
        try testing.expect(text.len > 0);
        inline for (errors[index + 1 ..]) |second| {
            try testing.expect(!std.mem.eql(u8, text, message(@field(ParseError, second.name))));
        }
    }
}
