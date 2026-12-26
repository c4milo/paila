//! How the report writes a number: a time in seconds for the JSON, a count with commas and a time
//! with a unit for a person. Each call writes through the caller's writer and allocates nothing.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");

const Writer = std.Io.Writer;

/// `ns` in seconds, with each of its nine digits after the point: 310 µs is `0.000310000`.
pub fn seconds(writer: *Writer, ns: u64) Writer.Error!void {
    try writer.print("{d}.{d:0>9}", .{ ns / constants.ns_per_s, ns % constants.ns_per_s });
}

/// `numerator / denominator` with `digits` digits after the point, where `parts` is 10 to the
/// power of `digits`. The value is cut, not rounded, so a rate under 1 never reads as 1.
pub fn ratio(writer: *Writer, numerator: u64, denominator: u64, parts: u64, comptime digits: u32) Writer.Error!void {
    assert(denominator > 0);
    const scaled: u128 = @as(u128, numerator) * parts / denominator;
    const format = std.fmt.comptimePrint("{{d}}.{{d:0>{d}}}", .{digits});
    try writer.print(format, .{ scaled / parts, scaled % parts });
}

/// `value` with a comma between each three digits: 200,000.
pub fn count(writer: *Writer, value: u64) Writer.Error!void {
    var digits: [constants.u64_digits_max]u8 = undefined;
    const text = std.fmt.bufPrint(&digits, "{d}", .{value}) catch unreachable;
    for (text, 0..) |digit, index| {
        const left = text.len - index;
        if (index > 0 and left % constants.digits_per_group == 0) try writer.writeByte(',');
        try writer.writeByte(digit);
    }
}

/// A count with commas, a space, and its word: `one` for 1, and `many` for each other count.
pub fn counted(writer: *Writer, value: u64, one: []const u8, many: []const u8) Writer.Error!void {
    try count(writer, value);
    try writer.writeByte(' ');
    try writer.writeAll(if (value == 1) one else many);
}

/// `ns` with the unit that shows it in three significant digits: 850 ns, 4.20 µs, 19.0 µs,
/// 310 µs, 2.10 ms, 1.50 s.
pub fn duration(writer: *Writer, ns: u64) Writer.Error!void {
    if (ns < constants.ns_per_us) return writer.print("{d} ns", .{ns});
    const unit: u64, const name: []const u8 = if (ns < constants.ns_per_ms)
        .{ constants.ns_per_us, "µs" }
    else if (ns < constants.ns_per_s)
        .{ constants.ns_per_ms, "ms" }
    else
        .{ constants.ns_per_s, "s" };
    const whole = ns / unit;
    const rest = ns % unit;
    if (whole >= constants.one_digit_below) return writer.print("{d} {s}", .{ whole, name });
    if (whole >= constants.two_digits_below) {
        return writer.print("{d}.{d} {s}", .{ whole, rest * constants.decimal / unit, name });
    }
    try writer.print("{d}.{d:0>2} {s}", .{ whole, rest * constants.per_cent / unit, name });
}

const testing = std.testing;

/// The buffer for one number that the tests below write.
const test_buffer_len = 64;

fn expect_written(expected: []const u8, comptime call: anytype, arguments: anytype) !void {
    var buffer: [test_buffer_len]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try @call(.auto, call, .{&writer} ++ arguments);
    try testing.expectEqualStrings(expected, writer.buffered());
}

test "design §11.1: a time is in seconds, with nine digits after the point" {
    try expect_written("0.000000000", seconds, .{@as(u64, 0)});
    try expect_written("0.000310000", seconds, .{@as(u64, 310_000)});
    try expect_written("5.000300001", seconds, .{@as(u64, 5_000_300_001)});
    try expect_written("60.000000000", seconds, .{@as(u64, 60_000_000_000)});
}

test "design §11.1: a ratio is cut, so a rate under 1 never reads as 1" {
    try expect_written("1.000000", ratio, .{ @as(u64, 7), @as(u64, 7), constants.parts_per_million, 6 });
    try expect_written("0.999999", ratio, .{ @as(u64, 9_999_999), @as(u64, 10_000_000), constants.parts_per_million, 6 });
    try expect_written("0.500000", ratio, .{ @as(u64, 1), @as(u64, 2), constants.parts_per_million, 6 });
    try expect_written("0.39", ratio, .{ @as(u64, 1_930), @as(u64, 4_900), constants.per_cent, 2 });
    try expect_written("39997.600", ratio, .{ @as(u64, 199_988_000), @as(u64, 5_000), constants.per_mille, 3 });
}

test "design §11.2: a count has a comma between each three digits" {
    try expect_written("0", count, .{@as(u64, 0)});
    try expect_written("999", count, .{@as(u64, 999)});
    try expect_written("1,000", count, .{@as(u64, 1_000)});
    try expect_written("200,000", count, .{@as(u64, 200_000)});
    try expect_written("12,345,678", count, .{@as(u64, 12_345_678)});
    try expect_written("18,446,744,073,709,551,615", count, .{@as(u64, std.math.maxInt(u64))});
}

test "design §11.2: a time shows three significant digits and its unit" {
    try expect_written("0 ns", duration, .{@as(u64, 0)});
    try expect_written("850 ns", duration, .{@as(u64, 850)});
    try expect_written("1.00 µs", duration, .{@as(u64, 1_000)});
    try expect_written("4.20 µs", duration, .{@as(u64, 4_209)});
    try expect_written("19.0 µs", duration, .{@as(u64, 19_099)});
    try expect_written("310 µs", duration, .{@as(u64, 310_999)});
    try expect_written("2.10 ms", duration, .{@as(u64, 2_104_000)});
    try expect_written("50.0 ms", duration, .{@as(u64, 50_000_000)});
    try expect_written("999 ms", duration, .{@as(u64, 999_999_999)});
    try expect_written("1.50 s", duration, .{@as(u64, 1_500_000_000)});
    try expect_written("60.0 s", duration, .{@as(u64, 60_000_000_000)});
}

/// Writes `text` as a JSON string (RFC 8259 §7): a quote, a backslash and each byte under a space
/// are escaped, and each other byte goes out as it is.
pub fn json_string(writer: *Writer, text: []const u8) Writer.Error!void {
    try writer.writeByte('"');
    for (text) |byte| {
        switch (byte) {
            '"' => try writer.writeAll("\\\""),
            '\\' => try writer.writeAll("\\\\"),
            else => if (byte < ' ') try writer.print("\\u{x:0>4}", .{byte}) else try writer.writeByte(byte),
        }
    }
    try writer.writeByte('"');
}

test "decision 22: a JSON string escapes a quote, a backslash and a control byte" {
    try expect_written("\"a\\\"b\\\\c\\u000ad\"", json_string, .{@as([]const u8, "a\"b\\c\nd")});
    try expect_written("\"\"", json_string, .{@as([]const u8, "")});
}

test "decision 24: a count takes its word: one for 1, and many for 0 and for each other count" {
    var buffer: [64]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try counted(&writer, 1, "header", "headers");
    try counted(&writer, 0, "byte", "bytes");
    try counted(&writer, 1_234, "byte", "bytes");
    try std.testing.expectEqualStrings("1 header0 bytes1,234 bytes", writer.buffered());
}
