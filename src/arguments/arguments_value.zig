//! The value of each flag (docs/design.md §10): a number inside its limit, a duration, a
//! protocol, a format, a pin and a list of cores. Each function is pure.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const arguments = @import("arguments.zig");

const ParseError = arguments.ParseError;
const Options = arguments.Options;
const Protocol = arguments.Protocol;
const OutputFormat = arguments.OutputFormat;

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

const seconds_suffix = "s";

/// `-z <n>s`: the seconds of the plan, as oha writes them.
pub fn seconds_of(value: []const u8, most: u32) ParseError!u32 {
    if (!std.mem.endsWith(u8, value, seconds_suffix)) return error.InvalidValue;
    return number(u32, value[0 .. value.len - seconds_suffix.len], most);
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

pub fn format_of(value: []const u8) ParseError!OutputFormat {
    if (std.mem.eql(u8, value, "text")) return .text;
    if (std.mem.eql(u8, value, "json")) return .json;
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
