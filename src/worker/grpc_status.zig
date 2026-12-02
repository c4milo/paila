//! The status of a gRPC call (decision 31): the grpc-status of the response's trailer section,
//! or of its header section when the server answered with a head alone (gRPC's "gRPC over
//! HTTP2", "Responses", Trailers-Only).
const std = @import("std");
const constants = @import("constants.zig");

/// The field that carries the status (gRPC's "Responses": Status → "grpc-status" 1*DIGIT).
const field_name = "grpc-status";
/// The base of the status's digits.
const decimal = 10;
/// The digits of the greatest code, 16.
const digits_max = 2;

/// The code of `response`'s grpc-status, or null when the response carries none, or one that is
/// no code of 0 to 16.
pub fn of(response: anytype) ?u8 {
    const text = response.trailers.get(field_name) orelse response.headers.get(field_name) orelse return null;
    return code_of(text);
}

fn code_of(text: []const u8) ?u8 {
    if (text.len == 0 or text.len > digits_max) return null;
    // gRPC's "Responses": Status → "grpc-status" 1*DIGIT. The parse refuses a sign, a space and
    // each other byte that is no digit, and two bytes hold no `_` between digits.
    const code = std.fmt.parseUnsigned(u8, text, decimal) catch return null;
    // gRPC's "Status codes and their use in gRPC": the codes are 0 to 16.
    if (code >= constants.grpc_codes) return null;
    return code;
}

const testing = std.testing;

test "decision 31: a grpc-status is a code of 0 to 16, in digits alone" {
    try testing.expectEqual(0, code_of("0"));
    try testing.expectEqual(3, code_of("3"));
    try testing.expectEqual(16, code_of("16"));
    for ([_][]const u8{ "", "17", "99", "100", "-1", "+3", " 3", "3 ", "x", "0x3", "_3", "3_", "1_6" }) |bad| {
        try testing.expectEqual(null, code_of(bad));
    }
}

/// A response's two sections, as colibri's client holds them, for the tests.
const Sections = struct {
    headers: Section = .{},
    trailers: Section = .{},
    const Section = struct {
        status: ?[]const u8 = null,
        fn get(section: *const Section, name: []const u8) ?[]const u8 {
            std.debug.assert(std.mem.eql(u8, name, field_name));
            return section.status;
        }
    };
};

test "decision 31: the trailers' grpc-status counts, and the head's when no trailer carries one" {
    try testing.expectEqual(0, of(&Sections{ .trailers = .{ .status = "0" } }));
    try testing.expectEqual(3, of(&Sections{ .headers = .{ .status = "3" } }));
    try testing.expectEqual(5, of(&Sections{ .headers = .{ .status = "3" }, .trailers = .{ .status = "5" } }));
    try testing.expectEqual(null, of(&Sections{}));
    try testing.expectEqual(null, of(&Sections{ .trailers = .{ .status = "ok" } }));
}
