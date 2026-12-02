//! The value of each flag (docs/design.md §10): a number inside its limit, a duration, bursts,
//! a protocol, a format, a pin and a list of cores. Each function is pure.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const arguments = @import("arguments.zig");

const ParseError = arguments.ParseError;
const Options = arguments.Options;
const Protocol = arguments.Protocol;
const Format = arguments.Format;

pub fn non_empty(value: []const u8) ParseError![]const u8 {
    if (value.len == 0) return error.InvalidValue;
    return value;
}

/// The base of each number on the command line.
const decimal = 10;

/// A whole number from 1 to `most`, in decimal digits alone.
pub fn number(comptime T: type, value: []const u8, most: T) ParseError!T {
    if (value.len == 0) return error.InvalidValue;
    for (value) |byte| {
        if (!std.ascii.isDigit(byte)) return error.InvalidValue;
    }
    const parsed = std.fmt.parseInt(T, value, decimal) catch return error.OutOfRange;
    if (parsed == 0 or parsed > most) return error.OutOfRange;
    return parsed;
}

/// A duration: a whole number and a unit, `us`, `ms`, `s`, `m` or `h`, from `least_ns` to
/// `most_ns`. Returns nanoseconds.
pub fn duration_ns_of(value: []const u8, least_ns: u64, most_ns: u64) ParseError!u64 {
    const units = [_]struct { []const u8, u64 }{
        // The longer suffixes first: `ms` and `us` end in `s`.
        .{ "us", constants.ns_per_us },
        .{ "ms", constants.ns_per_ms },
        .{ "s", constants.ns_per_s },
        .{ "m", constants.ns_per_minute },
        .{ "h", constants.ns_per_hour },
    };
    for (units) |unit| {
        if (!std.mem.endsWith(u8, value, unit[0])) continue;
        const count = try digits_of(value[0 .. value.len - unit[0].len]);
        const ns = std.math.mul(u64, count, unit[1]) catch return error.OutOfRange;
        if (ns < least_ns or ns > most_ns) return error.OutOfRange;
        return ns;
    }
    return error.InvalidValue;
}

/// A rate from 1 to `most` (decision 27): digits, a point and more digits, and `k` or `M` for
/// thousands or millions. The value must be whole: `1.5k` is 1,500, and `1.5` is refused. A
/// value under 1, as `0.5`, is `RateUnderOne`, whose message names the bursts that make it.
pub fn rate_of(value: []const u8, most: u64) ParseError!u64 {
    if (value.len == 0) return error.InvalidValue;
    const scale: u64, const digits = switch (value[value.len - 1]) {
        'k' => .{ thousand, value[0 .. value.len - 1] },
        'M' => .{ million, value[0 .. value.len - 1] },
        else => .{ 1, value },
    };
    const point = std.mem.indexOfScalar(u8, digits, '.') orelse digits.len;
    const whole = try digits_of(digits[0..point]);
    const fraction = try fraction_of(digits[point..]);
    const scaled_whole = std.math.mul(u64, whole, scale) catch return error.OutOfRange;
    const scaled_parts = fraction.parts * scale;
    // A value over 0 and under 1, as `0.5`, has bursts that make it.
    if (scaled_whole == 0 and scaled_parts > 0 and scaled_parts < fraction.places) return error.RateUnderOne;
    if (scaled_parts % fraction.places != 0) return error.InvalidValue;
    const rate = std.math.add(u64, scaled_whole, scaled_parts / fraction.places) catch return error.OutOfRange;
    if (rate == 0 or rate > most) return error.OutOfRange;
    return rate;
}

/// The part of a rate after its point: `.5` is 5 parts of 10, and none is 0 parts of 1. A
/// fraction holds at most six digits, the places of a million.
fn fraction_of(text: []const u8) ParseError!struct { parts: u64, places: u64 } {
    if (text.len == 0) return .{ .parts = 0, .places = 1 };
    const digits = text[1..];
    if (digits.len == 0 or digits.len > fraction_digits_max) return error.InvalidValue;
    var places: u64 = 1;
    for (0..digits.len) |_| places *= decimal;
    return .{ .parts = try digits_of(digits), .places = places };
}
const thousand: u64 = 1_000;
const million: u64 = 1_000_000;
const fraction_digits_max = 6;

/// A time of whole seconds from 1 to `most` (decision 27): bare digits are seconds, and a unit
/// of `duration_ns_of` gives the rest, as long as the time is whole seconds.
pub fn whole_seconds_of(value: []const u8, most: u32) ParseError!u32 {
    if (value.len > 0 and std.ascii.isDigit(value[value.len - 1])) {
        const seconds = try digits_of(value);
        if (seconds == 0 or seconds > most) return error.OutOfRange;
        return @intCast(seconds);
    }
    const ns = try duration_ns_of(value, constants.ns_per_s, @as(u64, most) * constants.ns_per_s);
    if (ns % constants.ns_per_s != 0) return error.WholeSeconds;
    return @intCast(ns / constants.ns_per_s);
}

/// A whole number of decimal digits alone, from 0 to the greatest of 64 bits.
fn digits_of(value: []const u8) ParseError!u64 {
    if (value.len == 0) return error.InvalidValue;
    for (value) |byte| {
        if (!std.ascii.isDigit(byte)) return error.InvalidValue;
    }
    return std.fmt.parseInt(u64, value, decimal) catch error.OutOfRange;
}

/// A whole number from 0 to the greatest of 64 bits, in decimal digits alone: a seed.
pub fn seed_of(value: []const u8) ParseError!u64 {
    return digits_of(value);
}

/// `--bursts <n>/<time>` (decision 30): `n` requests at one instant, each `time`. Sets the
/// requests of a burst and the time between two.
pub fn bursts_of(options: *Options, value: []const u8) ParseError!void {
    const slash = std.mem.indexOfScalar(u8, value, '/') orelse return error.InvalidValue;
    const count = try number(u64, value[0..slash], constants.burst_requests_max);
    const period_ns = try duration_ns_of(value[slash + 1 ..], constants.burst_period_ns_min, constants.burst_period_ns_max);
    assert(count > 0 and period_ns > 0);
    options.burst_count = count;
    options.burst_period_ns = period_ns;
}

/// `--progress <live | lines | none>` (decisions 30 and 32).
pub fn progress_of(value: []const u8) ParseError!arguments.Progress {
    if (std.mem.eql(u8, value, "live")) return .live;
    if (std.mem.eql(u8, value, "lines")) return .lines;
    if (std.mem.eql(u8, value, "none")) return .none;
    return error.InvalidValue;
}

/// `--arrivals <even | random>`: whether the planned instants are drawn at random.
pub fn random_of(value: []const u8) ParseError!bool {
    if (std.mem.eql(u8, value, "even")) return false;
    if (std.mem.eql(u8, value, "random")) return true;
    return error.InvalidValue;
}

pub fn protocol_of(value: []const u8) ParseError!Protocol {
    if (std.mem.eql(u8, value, "1.1")) return .h11;
    if (std.mem.eql(u8, value, "2")) return .h2;
    if (std.mem.eql(u8, value, "3")) return .h3;
    return error.InvalidValue;
}

pub fn format_of(value: []const u8) ParseError!Format {
    if (std.mem.eql(u8, value, "text")) return .text;
    if (std.mem.eql(u8, value, "json")) return .json;
    return error.InvalidValue;
}

pub fn color_of(value: []const u8) ParseError!arguments.Color {
    inline for (@typeInfo(arguments.Color).@"enum".fields) |field| {
        if (std.mem.eql(u8, value, field.name)) return @enumFromInt(field.value);
    }
    return error.InvalidValue;
}

const hex_digits_per_byte = 2;

/// `--pin <sha256>`: 64 hex digits.
pub fn add_pin(options: *Options, value: []const u8) ParseError!void {
    if (options.pins_count == constants.pins_max) return error.TooManyPins;
    if (value.len != hex_digits_per_byte * constants.pin_len) return error.InvalidValue;
    const pin = &options.pins[options.pins_count];
    _ = std.fmt.hexToBytes(pin, value) catch return error.InvalidValue;
    options.pins_count += 1;
}

/// `--cpus <list>`: core numbers and ranges of them, with commas between: `2,3` or `2-5,8`.
/// Each core is named once. Sets `options.cpus`.
pub fn add_cores(options: *Options, value: []const u8) ParseError!void {
    if (value.len == 0) return error.InvalidValue;
    var parts = std.mem.splitScalar(u8, value, ',');
    while (parts.next()) |part| {
        const dash = std.mem.indexOfScalar(u8, part, '-');
        const first = try core_of(if (dash) |at| part[0..at] else part);
        const last = if (dash) |at| try core_of(part[at + 1 ..]) else first;
        if (last < first) return error.InvalidValue;
        // Bounded: a range holds `core_max` cores at most.
        for (first..@as(usize, last) + 1) |core| try add_core(options, @intCast(core));
    }
    assert(options.cpus_count > 0);
}

fn add_core(options: *Options, core: u16) ParseError!void {
    if (std.mem.indexOfScalar(u16, options.cores(), core) != null) return error.Repeated;
    if (options.cpus_count == constants.workers_max) return error.OutOfRange;
    options.cpus[options.cpus_count] = core;
    options.cpus_count += 1;
}

/// A core's number: 0 to `core_max`, in decimal digits alone.
fn core_of(value: []const u8) ParseError!u16 {
    if (value.len == 0) return error.InvalidValue;
    for (value) |byte| {
        if (!std.ascii.isDigit(byte)) return error.InvalidValue;
    }
    const parsed = std.fmt.parseInt(u16, value, decimal) catch return error.OutOfRange;
    if (parsed > constants.core_max) return error.OutOfRange;
    return parsed;
}

const testing = std.testing;

test "decision 25: a duration is a whole number and a unit, inside its limits" {
    const most = 3_600 * 1_000_000_000;
    try testing.expectEqual(250_000, try duration_ns_of("250us", 1, most));
    try testing.expectEqual(1_000_000, try duration_ns_of("1ms", 1, most));
    try testing.expectEqual(2_000_000_000, try duration_ns_of("2s", 1, most));
    try testing.expectEqual(120_000_000_000, try duration_ns_of("2m", 1, most));
    try testing.expectEqual(most, try duration_ns_of("1h", 1, most));
    for ([_][]const u8{ "", "5", "ms", "1.5s", "-1s", "1 s", "1sec", "s1" }) |bad| {
        try testing.expectError(error.InvalidValue, duration_ns_of(bad, 1, most));
    }
    try testing.expectError(error.OutOfRange, duration_ns_of("2h", 1, most));
    try testing.expectError(error.OutOfRange, duration_ns_of("99us", 100_000, most));
    try testing.expectEqual(100_000, try duration_ns_of("100us", 100_000, most));
    try testing.expectError(error.OutOfRange, duration_ns_of("99999999999999999999s", 1, most));
    try testing.expectEqual(0, try seed_of("0"));
    try testing.expectEqual(std.math.maxInt(u64), try seed_of("18446744073709551615"));
    try testing.expectError(error.OutOfRange, seed_of("18446744073709551616"));
    try testing.expectError(error.InvalidValue, seed_of("x"));
}

test "decision 27: a rate takes k and M, and must be whole" {
    try testing.expectEqual(40_000, try rate_of("40000", constants.rate_max));
    try testing.expectEqual(40_000, try rate_of("40k", constants.rate_max));
    try testing.expectEqual(1_500, try rate_of("1.5k", constants.rate_max));
    try testing.expectEqual(1_500_000, try rate_of("1.5M", constants.rate_max));
    try testing.expectEqual(1_234_567, try rate_of("1.234567M", constants.rate_max));
    try testing.expectEqual(constants.rate_max, try rate_of("10M", constants.rate_max));
    try testing.expectEqual(1, try rate_of("1", constants.rate_max));
    try testing.expectEqual(5, try rate_of("5.0", constants.rate_max));
    // A fraction holds six digits at most: "1.1000000k" is 1,100 with seven, and is refused.
    for ([_][]const u8{ "", "k", "1.5", "1.", ".5k", "1.0001k", "1.2345678M", "1.1000000k", "1e3", "1K", "1m", "-1", "1 k" }) |bad| {
        try testing.expectError(error.InvalidValue, rate_of(bad, constants.rate_max));
    }
    try testing.expectError(error.RateUnderOne, rate_of("0.5", constants.rate_max));
    try testing.expectError(error.OutOfRange, rate_of("0", constants.rate_max));
    try testing.expectError(error.OutOfRange, rate_of("10.000001M", constants.rate_max));
    try testing.expectError(error.OutOfRange, rate_of("99999999999999999999k", constants.rate_max));
}

test "decision 27: a plan's time is whole seconds, with a unit or none" {
    try testing.expectEqual(30, try whole_seconds_of("30", constants.seconds_max));
    try testing.expectEqual(30, try whole_seconds_of("30s", constants.seconds_max));
    try testing.expectEqual(600, try whole_seconds_of("10m", constants.seconds_max));
    try testing.expectEqual(constants.seconds_max, try whole_seconds_of("24h", constants.seconds_max));
    try testing.expectEqual(2, try whole_seconds_of("2000ms", constants.seconds_max));
    try testing.expectError(error.WholeSeconds, whole_seconds_of("1500ms", constants.seconds_max));
    try testing.expectError(error.OutOfRange, whole_seconds_of("500ms", constants.seconds_max));
    try testing.expectError(error.OutOfRange, whole_seconds_of("0", constants.seconds_max));
    try testing.expectError(error.OutOfRange, whole_seconds_of("25h", constants.seconds_max));
    try testing.expectError(error.OutOfRange, whole_seconds_of("86401", constants.seconds_max));
    for ([_][]const u8{ "", "s", "1.5s", "5x", "-5" }) |bad| {
        try testing.expectError(error.InvalidValue, whole_seconds_of(bad, constants.seconds_max));
    }
}

test "decision 30: --bursts takes requests and a time, each inside its limits" {
    var options: Options = .{};
    try bursts_of(&options, "100/250ms");
    try testing.expectEqual(100, options.burst_count);
    try testing.expectEqual(250 * constants.ns_per_ms, options.burst_period_ns);
    try bursts_of(&options, "100000/1h");
    try testing.expectEqual(constants.burst_requests_max, options.burst_count);
    try testing.expectEqual(constants.burst_period_ns_max, options.burst_period_ns);
    try bursts_of(&options, "1/100us");
    try testing.expectEqual(constants.burst_period_ns_min, options.burst_period_ns);
    for ([_][]const u8{ "", "100", "/1s", "100/", "100/5", "1.5/1s", "100 /1s", "100/1s/2" }) |bad| {
        options = .{};
        try testing.expectError(error.InvalidValue, bursts_of(&options, bad));
        try testing.expectEqual(0, options.burst_count);
    }
    for ([_][]const u8{ "0/1s", "100001/1s", "1/99us", "1/61m" }) |far| {
        try testing.expectError(error.OutOfRange, bursts_of(&options, far));
    }
}

test "decision 22: --cpus takes cores and ranges of them, each once" {
    var options: Options = .{};
    try add_cores(&options, "2,3");
    try testing.expectEqualSlices(u16, &.{ 2, 3 }, options.cores());
    options = .{};
    try add_cores(&options, "0-2,8,1023");
    try testing.expectEqualSlices(u16, &.{ 0, 1, 2, 8, 1023 }, options.cores());
    for ([_][]const u8{ "", ",", "2,", "a", "2-", "-2", "3-2", "2--3", "2 ,3" }) |bad| {
        options = .{};
        try testing.expectError(error.InvalidValue, add_cores(&options, bad));
    }
    options = .{};
    try testing.expectError(error.Repeated, add_cores(&options, "2,2"));
    options = .{};
    try testing.expectError(error.Repeated, add_cores(&options, "1-3,2"));
    options = .{};
    try testing.expectError(error.OutOfRange, add_cores(&options, "1024"));
    // A list holds one core for each worker at most.
    options = .{};
    try add_cores(&options, "0-63");
    try testing.expectEqual(constants.workers_max, options.cpus_count);
    options = .{};
    try testing.expectError(error.OutOfRange, add_cores(&options, "0-64"));
}
