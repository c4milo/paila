//! The command line (docs/design.md §10). `parse` reads the arguments after the program's name
//! into `Options`, or names the argument it refuses. It reads slices alone: no file, no clock
//! and no allocation. The flags have paila's own names (decision 30).
const std = @import("std");
const assert = std.debug.assert;

pub const constants = @import("constants.zig");
const flag_module = @import("arguments_flag.zig");
const request = @import("arguments_request.zig");
const message_module = @import("arguments_message.zig");

const Flag = flag_module.Flag;
const Seen = flag_module.Seen;

pub const Protocol = enum { h11, h2, h3 };

/// `--format`: the report as text or as one JSON object.
pub const Format = enum { text, json };
/// `--color`: whether the text goes to a terminal in color (decision 29).
pub const Color = enum { auto, always, never };
/// `--progress`: one line redrawn in a terminal, one line a second, or none (decisions 30 and 32).
pub const Progress = enum { live, lines, none };

/// The SHA-256 of a server key's SubjectPublicKeyInfo.
pub const Pin = [constants.pin_len]u8;

pub const Options = struct {
    /// Where the URLs are: one positional URL, or a file of them. Exactly one is set.
    url: ?[]const u8 = null,
    urls_file: ?[]const u8 = null,
    /// `-r`, `-d`, `-c` and `-s`. The first three have no default.
    rate: u64 = 0,
    seconds: u32 = 0,
    /// `--warmup`: the seconds before the plan's measured ones, whose requests count in no
    /// histogram (decision 23).
    warmup_seconds: u32 = 0,
    /// Where the planned instants are (decision 25). `--bursts`: the time between two bursts
    /// and the requests of each, both 0 with none.
    /// `--arrivals random`, with the seed of `--seed`, 1 with none. `--ramp-to`: the rate at
    /// the plan's end.
    burst_period_ns: u64 = 0,
    burst_count: u64 = 0,
    random: bool = false,
    seed: ?u64 = null,
    ramp_to: ?u64 = null,
    connections: u32 = 0,
    streams: u16 = 1,
    /// `-t`: the time from a request's send at which the tool cancels it, or null for none
    /// (decision 26).
    timeout_ns: ?u64 = null,
    protocol: Protocol = .h11,
    /// What each request carries (decision 24). `-X`: the method, GET with no flag, and POST
    /// with a body and no flag. `-H` and `--content-type`: the headers, each name in lowercase
    /// in `header_names`. `--body`: the body, or `--body-file`: the file that holds it.
    method: ?[]const u8 = null,
    header_names: [constants.headers_max][constants.header_name_bytes_max]u8 = undefined,
    header_name_lens: [constants.headers_max]u8 = undefined,
    header_values: [constants.headers_max][]const u8 = undefined,
    headers_count: u32 = 0,
    body: ?[]const u8 = null,
    body_file: ?[]const u8 = null,
    /// `--grpc`: each request is a gRPC call, and each response's grpc-status counts (decision 31).
    grpc: bool = false,
    /// The trust of an `https` run (decision 9).
    /// `--pin-only`: the pinned keys alone, and no chain, date or name.
    pin_only: bool = false,
    cacert: ?[]const u8 = null,
    pins: [constants.pins_max]Pin = undefined,
    pins_count: u32 = 0,
    /// The workers asked for, or null to run one for each core.
    workers: ?u32 = null,
    /// `--cpus`: the core of each worker, the first `cpus_count` of `cpus` (decision 22).
    cpus: [constants.workers_max]u16 = undefined,
    cpus_count: u32 = 0,
    format: Format = .text,
    /// `--busy-poll`: the workers never block in the kernel (decision 28).
    busy_poll: bool = false,
    color: Color = .auto,
    /// `--progress`, or null when the command line names none: the terminal then decides (decision 32).
    progress: ?Progress = null,
    help: bool = false,
    version: bool = false,

    pub fn pinned(options: *const Options) []const Pin {
        return options.pins[0..options.pins_count];
    }

    /// The method of each request: the one of `-X`, or POST with a body or `--grpc`, or GET.
    pub fn method_named(options: *const Options) []const u8 {
        if (options.method) |method| return method;
        return if (options.body != null or options.body_file != null or options.grpc) "POST" else "GET";
    }

    /// The name of header `index`, in lowercase, and its value.
    pub fn header_name(options: *const Options, index: usize) []const u8 {
        assert(index < options.headers_count);
        return options.header_names[index][0..options.header_name_lens[index]];
    }

    pub fn header_value(options: *const Options, index: usize) []const u8 {
        assert(index < options.headers_count);
        return options.header_values[index];
    }

    /// The cores that `--cpus` names, in its order, or none.
    pub fn cores(options: *const Options) []const u16 {
        return options.cpus[0..options.cpus_count];
    }
};

pub const ParseError = error{
    UnknownFlag,
    MissingValue,
    InvalidValue,
    OutOfRange,
    Repeated,
    TooManyPins,
    MissingRate,
    MissingSeconds,
    MissingConnections,
    MissingUrl,
    UrlAndFile,
    PinOnlyNeedsPin,
    CpusAndWorkers,
    InvalidMethod,
    InvalidHeader,
    ReservedHeader,
    TooManyHeaders,
    BodyAndFile,
    BurstAndRate,
    PatternsConflict,
    SeedNeedsRandom,
    RampAndWarmup,
    BurstsTooFast,
    ManyUrls,
    RateUnderOne,
    WholeSeconds,
    GrpcOverH11,
    GrpcMethod,
    GrpcContentType,
};

/// What `parse` refused: the error, and the argument it names. `argument` is empty for an error
/// that names none, such as a missing `-r`. `flag` is the flag whose value was refused, or null.
pub const Refusal = struct {
    argument: []const u8 = "",
    flag: ?Flag = null,
    value: []const u8 = "",
};

/// The sentence the program prints for an error, and the form a flag takes
/// (`arguments_message.zig`).
pub const message = message_module.message;
pub const form = message_module.form;

/// Reads `arguments`, the command line without the program's name. On an error, `refusal` names
/// the argument. With `--help` or `--version` the other flags are not required.
pub fn parse(arguments: []const []const u8, refusal: *Refusal) ParseError!Options {
    var options: Options = .{};
    var seen: Seen = .{};
    refusal.* = .{};
    var index: usize = 0;
    while (index < arguments.len) : (index += 1) {
        refusal.* = .{ .argument = arguments[index] };
        index += try take(&options, &seen, arguments[index..], refusal);
    }
    refusal.* = .{};
    if (options.help or options.version) return options;
    options.protocol = flag_module.protocol_chosen(&seen, options.grpc);
    try require(&options);
    try request.require_grpc(&options);
    // Bursts set the rate: their requests over their period, and 1 at the least.
    if (options.burst_count > 0) {
        options.rate = @max(1, @as(u64, @intCast(@as(u128, options.burst_count) * constants.ns_per_s / options.burst_period_ns)));
    }
    return options;
}

/// Reads the first argument of `rest`, and its value when it is a flag that takes one. Returns
/// how many arguments past the first it read.
fn take(options: *Options, seen: *Seen, rest: []const []const u8, refusal: *Refusal) ParseError!usize {
    const argument = rest[0];
    if (argument.len == 0) return error.InvalidValue;
    if (argument[0] != '-') {
        if (options.url != null) return error.ManyUrls;
        options.url = argument;
        return 0;
    }
    const flag = Flag.named(argument) orelse return error.UnknownFlag;
    // `--pin` and `-H` may repeat. Each other flag is given once.
    if (flag != .pin and flag != .header and seen.flags.contains(flag)) return error.Repeated;
    seen.flags.insert(flag);
    if (!flag.takes_value()) {
        try flag_module.apply(options, seen, flag, "");
        return 0;
    }
    if (rest.len == 1) return error.MissingValue;
    // A value that `apply` refuses is named with its flag, whose form the program prints.
    refusal.flag = flag;
    refusal.value = rest[1];
    try flag_module.apply(options, seen, flag, rest[1]);
    refusal.flag = null;
    refusal.value = "";
    return 1;
}

/// The checks of the pattern's flags (decision 25): one pattern at most, and each with what it
/// needs.
fn require_pattern(options: *const Options) ParseError!void {
    const bursts = options.burst_count > 0;
    assert(bursts == (options.burst_period_ns > 0));
    if (bursts and options.rate > 0) return error.BurstAndRate;
    const patterns = @as(u32, @intFromBool(bursts)) + @intFromBool(options.random) + @intFromBool(options.ramp_to != null);
    if (patterns > 1) return error.PatternsConflict;
    if (options.seed != null and !options.random) return error.SeedNeedsRandom;
    if (options.ramp_to != null and options.warmup_seconds > 0) return error.RampAndWarmup;
    if (bursts and @as(u128, options.burst_count) * constants.ns_per_s > @as(u128, constants.rate_max) * options.burst_period_ns) return error.BurstsTooFast;
}

/// The checks that read more than one flag.
fn require(options: *const Options) ParseError!void {
    if (options.url != null and options.urls_file != null) return error.UrlAndFile;
    if (options.url == null and options.urls_file == null) return error.MissingUrl;
    try require_pattern(options);
    if (options.rate == 0 and options.burst_count == 0) return error.MissingRate;
    if (options.seconds == 0) return error.MissingSeconds;
    if (options.connections == 0) return error.MissingConnections;
    if (options.pin_only and options.pins_count == 0) return error.PinOnlyNeedsPin;
    if (options.cpus_count > 0 and options.workers != null) return error.CpusAndWorkers;
    if (options.body != null and options.body_file != null) return error.BodyAndFile;
    assert(options.streams >= 1 and options.streams <= constants.streams_max);
}

const testing = std.testing;

fn expect_refusal(expected: ParseError, argument: []const u8, arguments: []const []const u8) !void {
    var refusal: Refusal = .{};
    try testing.expectError(expected, parse(arguments, &refusal));
    try testing.expectEqualStrings(argument, refusal.argument);
}

const pin_text = "00112233445566778899aabbccddeeff00112233445566778899AABBCCDDEEFF";

test "design §10: the flags of an h2 load over TLS parse" {
    var refusal: Refusal = .{};
    const options = try parse(&.{
        "--progress", "lines",     "--urls", "urls.txt",   "-d",    "5s",     "-r", "40000", "--http-version",
        "2",          "--workers", "4",      "--pin-only", "--pin", pin_text, "-c", "8",     "-s",
        "16",         "--format",  "json",
    }, &refusal);
    try testing.expectEqualStrings("urls.txt", options.urls_file.?);
    try testing.expectEqual(null, options.url);
    try testing.expectEqual(5, options.seconds);
    try testing.expectEqual(40_000, options.rate);
    try testing.expectEqual(4, options.workers.?);
    try testing.expectEqual(Protocol.h2, options.protocol);
    try testing.expect(options.pin_only);
    try testing.expectEqual(8, options.connections);
    try testing.expectEqual(16, options.streams);
    try testing.expectEqual(Format.json, options.format);
    try testing.expectEqual(1, options.pinned().len);
    try testing.expectEqual(0x00, options.pinned()[0][0]);
    try testing.expectEqual(0xff, options.pinned()[0][31]);
    try testing.expectEqual(Progress.lines, options.progress.?);
}

test "design §10: the least command line, and its defaults" {
    var refusal: Refusal = .{};
    const options = try parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "http://127.0.0.1:8080/" }, &refusal);
    try testing.expectEqualStrings("http://127.0.0.1:8080/", options.url.?);
    try testing.expectEqual(Protocol.h11, options.protocol);
    try testing.expectEqual(1, options.streams);
    try testing.expectEqual(Format.text, options.format);
    try testing.expectEqual(null, options.workers);
    try testing.expectEqual(null, options.progress);
    try testing.expectEqual(null, options.cacert);
    try testing.expect(!options.pin_only and !options.help and !options.version);
    try testing.expect(!options.busy_poll);
}

test "decision 28: --busy-poll takes no value" {
    var refusal: Refusal = .{};
    const options = try parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "--busy-poll", "http://127.0.0.1:8080/" }, &refusal);
    try testing.expect(options.busy_poll);
    try testing.expectEqualStrings("http://127.0.0.1:8080/", options.url.?);
}

test "design §10: --http-version names each protocol, once" {
    var refusal: Refusal = .{};
    const base = [_][]const u8{ "-r", "1", "-d", "1s", "-c", "1", "http://127.0.0.1/" };
    try testing.expectEqual(Protocol.h11, (try parse(&(base ++ .{ "--http-version", "1.1" }), &refusal)).protocol);
    try testing.expectEqual(Protocol.h2, (try parse(&(base ++ .{ "--http-version", "2" }), &refusal)).protocol);
    try testing.expectEqual(Protocol.h3, (try parse(&(base ++ .{ "--http-version", "3" }), &refusal)).protocol);
    try expect_refusal(error.Repeated, "--http-version", &(base ++ .{ "--http-version", "2", "--http-version", "3" }));
    // paila keeps no second spelling of a version (the owner's ruling of 2026-12-02).
    try expect_refusal(error.UnknownFlag, "--http2", &(base ++ .{"--http2"}));
    try expect_refusal(error.InvalidValue, "--http-version", &(base ++ .{ "--http-version", "4" }));
}

test "design §10: each limit takes its last valid value and refuses the next" {
    var refusal: Refusal = .{};
    const tail = [_][]const u8{"http://127.0.0.1/"};
    try testing.expectEqual(constants.rate_max, (try parse(&(.{ "-r", "10000000", "-d", "1s", "-c", "1" } ++ tail), &refusal)).rate);
    try expect_refusal(error.OutOfRange, "-r", &(.{ "-r", "10000001", "-d", "1s", "-c", "1" } ++ tail));
    try expect_refusal(error.OutOfRange, "-r", &(.{ "-r", "0", "-d", "1s", "-c", "1" } ++ tail));
    try testing.expectEqual(constants.seconds_max, (try parse(&(.{ "-r", "1", "-d", "86400s", "-c", "1" } ++ tail), &refusal)).seconds);
    try expect_refusal(error.OutOfRange, "-d", &(.{ "-r", "1", "-d", "86401s", "-c", "1" } ++ tail));
    try testing.expectEqual(constants.connections_max, (try parse(&(.{ "-r", "1", "-d", "1s", "-c", "1024" } ++ tail), &refusal)).connections);
    try expect_refusal(error.OutOfRange, "-c", &(.{ "-r", "1", "-d", "1s", "-c", "1025" } ++ tail));
    try testing.expectEqual(constants.streams_max, (try parse(&(.{ "-r", "1", "-d", "1s", "-c", "1", "--http-version", "2", "-s", "16" } ++ tail), &refusal)).streams);
    try expect_refusal(error.OutOfRange, "-s", &(.{ "-r", "1", "-d", "1s", "-c", "1", "--http-version", "2", "-s", "17" } ++ tail));
    try testing.expectEqual(constants.workers_max, (try parse(&(.{ "-r", "1", "-d", "1s", "-c", "1", "--workers", "64" } ++ tail), &refusal)).workers.?);
    try expect_refusal(error.OutOfRange, "--workers", &(.{ "-r", "1", "-d", "1s", "-c", "1", "--workers", "65" } ++ tail));
}

test "decision 27: a value that is not of its flag's form is refused, and names its flag" {
    const tail = [_][]const u8{ "-c", "1", "http://127.0.0.1/" };
    try expect_refusal(error.InvalidValue, "-r", &(.{ "-r", "1e3", "-d", "1s" } ++ tail));
    try expect_refusal(error.InvalidValue, "-r", &(.{ "-r", "+5", "-d", "1s" } ++ tail));
    try expect_refusal(error.InvalidValue, "-r", &(.{ "-r", "", "-d", "1s" } ++ tail));
    try expect_refusal(error.InvalidValue, "-d", &(.{ "-r", "1", "-d", "5x" } ++ tail));
    try expect_refusal(error.InvalidValue, "-d", &(.{ "-r", "1", "-d", "s" } ++ tail));
    try expect_refusal(error.RateUnderOne, "-r", &(.{ "-r", "0.5", "-d", "1s" } ++ tail));
    try expect_refusal(error.WholeSeconds, "-d", &(.{ "-r", "1", "-d", "1500ms" } ++ tail));
    // The refusal names the flag and the value, whose form the program prints.
    var refusal: Refusal = .{};
    try testing.expectError(error.OutOfRange, parse(&(.{ "-r", "1", "-d", "1s", "-c", "2000", "http://h/" }), &refusal));
    try testing.expectEqual(Flag.connections, refusal.flag.?);
    try testing.expectEqualStrings("2000", refusal.value);
    try testing.expectError(error.ManyUrls, parse(&.{ "http://a/", "http://b/" }, &refusal));
    try testing.expectEqual(null, refusal.flag);
    // The long names take what the short ones take.
    const long = try parse(&.{ "--rate", "2k", "--duration", "10m", "--connections", "4", "--streams", "2", "--header", "x-a: 1", "--content-type", "a/b", "--body", "x", "http://h/" }, &refusal);
    try testing.expectEqual(2_000, long.rate);
    try testing.expectEqual(600, long.seconds);
    try testing.expectEqual(4, long.connections);
    try testing.expectEqual(2, long.streams);
    try testing.expectEqual(2, long.headers_count);
    try testing.expectEqualStrings("x", long.body.?);
    const filed = try parse(&.{ "--rate", "1", "--duration", "1", "--connections", "1", "--method", "PUT", "--body-file", "body.bin", "--timeout", "1s", "http://h/" }, &refusal);
    try testing.expectEqualStrings("body.bin", filed.body_file.?);
    try testing.expectEqualStrings("PUT", filed.method_named());
    try testing.expectEqual(constants.ns_per_s, filed.timeout_ns.?);
    try expect_refusal(error.OutOfRange, "-r", &(.{ "-r", "99999999999999999999999", "-d", "1s" } ++ tail));
}

test "design §10: an unknown flag, a flag twice and a flag with no value are refused" {
    const base = [_][]const u8{ "-r", "1", "-d", "1s", "-c", "1", "http://127.0.0.1/" };
    try expect_refusal(error.UnknownFlag, "--http3", &(base ++ .{"--http3"}));
    try expect_refusal(error.UnknownFlag, "-x", &(base ++ .{"-x"}));
    try expect_refusal(error.Repeated, "-r", &(base ++ .{ "-r", "1" }));
    try expect_refusal(error.Repeated, "--progress", &(base ++ .{ "--progress", "live", "--progress", "lines" }));
    try expect_refusal(error.ManyUrls, "http://127.0.0.2/", &(base ++ .{"http://127.0.0.2/"}));
    try expect_refusal(error.MissingValue, "-s", &(base ++ .{"-s"}));
    try expect_refusal(error.InvalidValue, "--format", &(base ++ .{ "--format", "csv" }));
    try expect_refusal(error.InvalidValue, "", &(base ++ .{""}));
}

test "design §10: -r, -d, -c and a URL are required, and a URL excludes a file" {
    try expect_refusal(error.MissingRate, "", &.{ "-d", "1s", "-c", "1", "http://127.0.0.1/" });
    try expect_refusal(error.MissingSeconds, "", &.{ "-r", "1", "-c", "1", "http://127.0.0.1/" });
    try expect_refusal(error.MissingConnections, "", &.{ "-r", "1", "-d", "1s", "http://127.0.0.1/" });
    try expect_refusal(error.MissingUrl, "", &.{ "-r", "1", "-d", "1s", "-c", "1" });
    try expect_refusal(error.UrlAndFile, "", &.{ "-r", "1", "-d", "1s", "-c", "1", "--urls", "f", "http://127.0.0.1/" });
}

test "decision 18: -s over h11 is the depth of each connection's pipeline" {
    var refusal: Refusal = .{};
    const options = try parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "-s", "2", "http://127.0.0.1/" }, &refusal);
    try testing.expectEqual(Protocol.h11, options.protocol);
    try testing.expectEqual(2, options.streams);
}

test "decision 9: --pin-only needs a pin, and a pin is 64 hex digits, eight at most" {
    const base = [_][]const u8{ "-r", "1", "-d", "1s", "-c", "1", "https://127.0.0.1/" };
    try expect_refusal(error.PinOnlyNeedsPin, "", &(base ++ .{"--pin-only"}));
    try expect_refusal(error.InvalidValue, "--pin", &(base ++ .{ "--pin", pin_text[0..62] }));
    try expect_refusal(error.InvalidValue, "--pin", &(base ++ .{ "--pin", "zz" ++ pin_text[2..] }));
    var refusal: Refusal = .{};
    // A pin with no --pin-only adds to the anchors' check, and --cacert names a bundle.
    const pinned = try parse(&(base ++ .{ "--pin", pin_text, "--pin", pin_text, "--cacert", "ca.pem" }), &refusal);
    try testing.expectEqual(2, pinned.pinned().len);
    try testing.expect(!pinned.pin_only);
    try testing.expectEqualStrings("ca.pem", pinned.cacert.?);
    const eight = [_][]const u8{ "--pin", pin_text } ** constants.pins_max;
    try testing.expectEqual(constants.pins_max, (try parse(&(base ++ eight), &refusal)).pins_count);
    try expect_refusal(error.TooManyPins, "--pin", &(base ++ eight ++ .{ "--pin", pin_text }));
}

test "decision 26: -t takes a duration from 1 ms to an hour, and null with no flag" {
    var refusal: Refusal = .{};
    const plain = try parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "http://h/" }, &refusal);
    try testing.expectEqual(null, plain.timeout_ns);
    const timed = try parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "-t", "250ms", "http://h/" }, &refusal);
    try testing.expectEqual(250 * constants.ns_per_ms, timed.timeout_ns.?);
    const long = try parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "--timeout", "1h", "http://h/" }, &refusal);
    try testing.expectEqual(constants.timeout_ns_max, long.timeout_ns.?);
    try expect_refusal(error.OutOfRange, "-t", &.{ "-t", "999us" });
    try expect_refusal(error.OutOfRange, "-t", &.{ "-t", "61m" });
    try expect_refusal(error.InvalidValue, "-t", &.{ "-t", "5" });
}

test "decision 25: one pattern at most, each with the flags it needs" {
    var refusal: Refusal = .{};
    const base = [_][]const u8{ "-d", "2s", "-c", "1", "http://h/" };
    const bursts = try parse(&(.{ "--bursts", "100/250ms" } ++ base), &refusal);
    try testing.expectEqual(250_000_000, bursts.burst_period_ns);
    try testing.expectEqual(100, bursts.burst_count);
    // 100 requests each 250 ms are 400 a second.
    try testing.expectEqual(400, bursts.rate);
    const slow = try parse(&(.{ "--bursts", "1/10s" } ++ base), &refusal);
    try testing.expectEqual(1, slow.rate);
    const random = try parse(&(.{ "-r", "50", "--arrivals", "random", "--seed", "7" } ++ base), &refusal);
    try testing.expect(random.random and random.seed.? == 7);
    const unseeded = try parse(&(.{ "-r", "50", "--arrivals", "random" } ++ base), &refusal);
    try testing.expect(unseeded.random and unseeded.seed == null);
    const even = try parse(&(.{ "-r", "50", "--arrivals", "even" } ++ base), &refusal);
    try testing.expect(!even.random and even.burst_count == 0 and even.ramp_to == null);
    const ramp = try parse(&(.{ "-r", "50", "--ramp-to", "900" } ++ base), &refusal);
    try testing.expectEqual(900, ramp.ramp_to.?);
    try expect_refusal(error.BurstAndRate, "", &(.{ "-r", "5", "--bursts", "5/1ms" } ++ base));
    try expect_refusal(error.PatternsConflict, "", &(.{ "-r", "5", "--arrivals", "random", "--ramp-to", "9" } ++ base));
    try expect_refusal(error.PatternsConflict, "", &(.{ "--bursts", "5/1ms", "--arrivals", "random" } ++ base));
    try expect_refusal(error.SeedNeedsRandom, "", &(.{ "-r", "5", "--seed", "7" } ++ base));
    try expect_refusal(error.RampAndWarmup, "", &(.{ "-r", "5", "--ramp-to", "9", "--warmup", "1s" } ++ base));
    try expect_refusal(error.MissingRate, "", &(.{ "--ramp-to", "9" } ++ base));
    try expect_refusal(error.InvalidValue, "--arrivals", &.{ "--arrivals", "poisson" });
    try expect_refusal(error.OutOfRange, "--bursts", &.{ "--bursts", "1/99us" });
    try expect_refusal(error.OutOfRange, "--bursts", &.{ "--bursts", "100001/1s" });
    try expect_refusal(error.Repeated, "--bursts", &.{ "--bursts", "1/1s", "--bursts", "2/1s" });
    // 1,000 each 100 µs is 10,000,000 a second, the most; 1,001 is more.
    const fastest = try parse(&(.{ "--bursts", "1000/100us" } ++ base), &refusal);
    try testing.expectEqual(constants.rate_max, fastest.rate);
    try expect_refusal(error.BurstsTooFast, "", &(.{ "--bursts", "1001/100us" } ++ base));
}

test "decision 24: -X, -H, --content-type, --body and --body-file say what each request carries" {
    var refusal: Refusal = .{};
    const plain = try parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "http://h/" }, &refusal);
    try testing.expectEqualStrings("GET", plain.method_named());
    try testing.expectEqual(0, plain.headers_count);
    try testing.expectEqual(null, plain.body);
    const post = try parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "-H", "X-A: 1", "-H", "x-b: 2", "--content-type", "text/plain", "--body", "payload", "http://h/" }, &refusal);
    // A body with no -X is a POST.
    try testing.expectEqualStrings("POST", post.method_named());
    try testing.expectEqualStrings("payload", post.body.?);
    try testing.expectEqual(3, post.headers_count);
    try testing.expectEqualStrings("x-b", post.header_name(1));
    try testing.expectEqualStrings("content-type", post.header_name(2));
    const put = try parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "-X", "PUT", "--body-file", "body.bin", "http://h/" }, &refusal);
    try testing.expectEqualStrings("PUT", put.method_named());
    try testing.expectEqualStrings("body.bin", put.body_file.?);
    try expect_refusal(error.BodyAndFile, "", &.{ "-r", "1", "-d", "1s", "-c", "1", "--body", "a", "--body-file", "f", "http://h/" });
    try expect_refusal(error.InvalidMethod, "-X", &.{ "-X", "CONNECT" });
    try expect_refusal(error.ReservedHeader, "-H", &.{ "-H", "Host: x" });
    try expect_refusal(error.Repeated, "-X", &.{ "-X", "PUT", "-X", "GET" });
    try expect_refusal(error.Repeated, "--content-type", &.{ "--content-type", "a/b", "--content-type", "c/d" });
}

test "decision 23: --warmup takes seconds, 0 with no flag, and its limit" {
    var refusal: Refusal = .{};
    const plain = try parse(&.{ "-r", "1", "-d", "1s", "-c", "1", "http://h/" }, &refusal);
    try testing.expectEqual(0, plain.warmup_seconds);
    const warmed = try parse(&.{ "-r", "1", "-d", "5s", "--warmup", "600s", "-c", "1", "http://h/" }, &refusal);
    try testing.expectEqual(600, warmed.warmup_seconds);
    try testing.expectEqual(5, warmed.seconds);
    try expect_refusal(error.OutOfRange, "--warmup", &.{ "--warmup", "601s" });
    try expect_refusal(error.InvalidValue, "--warmup", &.{ "--warmup", "5x" });
}

test "decision 22: --cpus names the workers' cores, and excludes --workers" {
    var refusal: Refusal = .{};
    const options = try parse(&.{ "-r", "1", "-d", "1s", "-c", "4", "--cpus", "2,3", "http://h/" }, &refusal);
    try testing.expectEqualSlices(u16, &.{ 2, 3 }, options.cores());
    try testing.expectEqual(null, options.workers);
    try expect_refusal(error.CpusAndWorkers, "", &.{ "-r", "1", "-d", "1s", "-c", "4", "--cpus", "2", "--workers", "1", "http://h/" });
    try expect_refusal(error.Repeated, "--cpus", &.{ "--cpus", "2,2" });
    const none = try parse(&.{ "-r", "1", "-d", "1s", "-c", "4", "http://h/" }, &refusal);
    try testing.expectEqual(0, none.cores().len);
}

test "design §10: --help and --version need no other flag" {
    var refusal: Refusal = .{};
    try testing.expect((try parse(&.{"--help"}, &refusal)).help);
    try testing.expect((try parse(&.{"-h"}, &refusal)).help);
    try testing.expect((try parse(&.{"--version"}, &refusal)).version);
    try testing.expect((try parse(&.{"-V"}, &refusal)).version);
    try testing.expectEqual(Progress.live, (try parse(&.{ "-r", "1", "--progress", "live", "--help" }, &refusal)).progress.?);
}

test {
    _ = @import("arguments_value.zig");
    _ = @import("arguments_flag.zig");
    _ = @import("arguments_request.zig");
    _ = @import("arguments_message.zig");
}
