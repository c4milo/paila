//! The gRPC statuses of a run under `--grpc` (decision 31), in each form of the report: the JSON
//! member `grpcStatusDistribution`, the text line `grpc` and the terminal's row.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const format = @import("report_format.zig");
const paint = @import("report_paint.zig");

const Writer = std.Io.Writer;

/// The answered requests of each gRPC status, and those whose response carried no status that is
/// a code.
pub const Grpc = struct {
    codes: [constants.grpc_codes]u64,
    missing: u64,

    fn answered(grpc: *const Grpc) u64 {
        var total = grpc.missing;
        for (grpc.codes) |count| total += count;
        return total;
    }
};

/// The key of the requests with no status, in the JSON and in the text.
const missing_name = "none";

/// `"grpcStatusDistribution"`: null for a run with no `--grpc`, and else each code with a count
/// over 0, as oha writes `statusCodeDistribution`, and `none` for the responses with no status.
pub fn json(grpc: ?*const Grpc, writer: *Writer) Writer.Error!void {
    try writer.writeAll("    \"grpcStatusDistribution\": ");
    const counted = grpc orelse return writer.writeAll("null,\n");
    try writer.writeAll("{");
    var first = true;
    for (counted.codes, 0..) |count, code| {
        if (count == 0) continue;
        try writer.print("{s} \"{d}\": {d}", .{ if (first) "" else ",", code, count });
        first = false;
    }
    if (counted.missing > 0) try writer.print("{s} \"" ++ missing_name ++ "\": {d}", .{ if (first) "" else ",", counted.missing });
    try writer.writeAll(if (counted.answered() == 0) "},\n" else " },\n");
}

/// The text line's value: each code with a count, by its number and its name, then the responses
/// with no status, or `none` when no request was answered.
pub fn text(grpc: *const Grpc, writer: *Writer) Writer.Error!void {
    if (grpc.answered() == 0) return writer.writeAll("no response");
    var first = true;
    for (grpc.codes, 0..) |count, code| {
        if (count == 0) continue;
        try writer.print("{s}{d} {s}: ", .{ if (first) "" else ", ", code, constants.grpc_code_names[code] });
        try format.count(writer, count);
        first = false;
    }
    if (grpc.missing == 0) return;
    try writer.writeAll(if (first) missing_name ++ ": " else ", " ++ missing_name ++ ": ");
    try format.count(writer, grpc.missing);
}

/// The terminal's row: OK in green, each other code in red, and the responses with no status in
/// amber.
pub fn painted(grpc: *const Grpc, writer: *Writer) Writer.Error!void {
    try paint.label(writer, "grpc");
    if (grpc.answered() == 0) try paint.painted(writer, .dim, "no response");
    var first = true;
    for (grpc.codes, 0..) |count, code| {
        if (count == 0) continue;
        if (!first) try writer.writeAll("  ");
        try paint.color(writer, if (code == ok) .green else .red);
        try writer.print("{d} {s}" ++ paint.reset ++ " ", .{ code, constants.grpc_code_names[code] });
        try format.count(writer, count);
        first = false;
    }
    if (grpc.missing > 0) {
        if (!first) try writer.writeAll("  ");
        try paint.painted(writer, .amber, missing_name);
        try writer.writeAll(" ");
        try format.count(writer, grpc.missing);
    }
    try writer.writeAll("\n");
}

/// The code of a call that succeeded (gRPC's "Status codes and their use in gRPC").
const ok = 0;

comptime {
    assert(constants.grpc_code_names.len == constants.grpc_codes);
}

const testing = std.testing;

fn written(buffer: []u8, comptime write: anytype, grpc: anytype) []const u8 {
    var writer: Writer = .fixed(buffer);
    write(grpc, &writer) catch unreachable;
    return writer.buffered();
}

test "decision 31: the JSON is null with no --grpc, and else each code with a count" {
    var buffer: [256]u8 = undefined;
    try testing.expectEqualStrings("    \"grpcStatusDistribution\": null,\n", written(&buffer, json, null));
    var grpc: Grpc = .{ .codes = @splat(0), .missing = 0 };
    try testing.expectEqualStrings("    \"grpcStatusDistribution\": {},\n", written(&buffer, json, &grpc));
    grpc.codes[0] = 1490;
    grpc.codes[16] = 10;
    grpc.missing = 2;
    try testing.expectEqualStrings("    \"grpcStatusDistribution\": { \"0\": 1490, \"16\": 10, \"none\": 2 },\n", written(&buffer, json, &grpc));
    grpc.codes = @splat(0);
    try testing.expectEqualStrings("    \"grpcStatusDistribution\": { \"none\": 2 },\n", written(&buffer, json, &grpc));
}

test "decision 31: the text names each code with a count, and the responses with none" {
    var buffer: [256]u8 = undefined;
    var grpc: Grpc = .{ .codes = @splat(0), .missing = 0 };
    try testing.expectEqualStrings("no response", written(&buffer, text, &grpc));
    grpc.codes[0] = 1490;
    grpc.codes[3] = 10;
    try testing.expectEqualStrings("0 OK: 1,490, 3 INVALID_ARGUMENT: 10", written(&buffer, text, &grpc));
    grpc.missing = 2;
    try testing.expectEqualStrings("0 OK: 1,490, 3 INVALID_ARGUMENT: 10, none: 2", written(&buffer, text, &grpc));
    grpc.codes = @splat(0);
    try testing.expectEqualStrings("none: 2", written(&buffer, text, &grpc));
}

test "decision 31: the terminal paints OK green, another code red and a missing status amber" {
    var buffer: [512]u8 = undefined;
    var grpc: Grpc = .{ .codes = @splat(0), .missing = 1 };
    grpc.codes[0] = 5;
    grpc.codes[14] = 2;
    const row = written(&buffer, painted, &grpc);
    try testing.expect(std.mem.find(u8, row, "\x1b[38;5;42m0 OK" ++ paint.reset ++ " 5") != null);
    try testing.expect(std.mem.find(u8, row, "\x1b[38;5;203m14 UNAVAILABLE" ++ paint.reset ++ " 2") != null);
    try testing.expect(std.mem.find(u8, row, "\x1b[38;5;215mnone" ++ paint.reset ++ " 1") != null);
    try testing.expect(std.mem.endsWith(u8, row, "\n"));
}
