//! The causes a request ends for with no response (docs/design.md §11.1). The output names each
//! one once, in `errorDistribution`.
const std = @import("std");
const colibri = @import("colibri");

const client = colibri.client;

pub const ErrorKind = enum {
    refused,
    reset,
    closed,
    malformed,
    invalid,
    too_large,
    queue_full,
    no_response,
    preamble_failed,
    timeout,

    pub const count = @typeInfo(ErrorKind).@"enum".fields.len;

    /// The name the output writes.
    pub fn name(kind: ErrorKind) []const u8 {
        return switch (kind) {
            .refused => "refused",
            .reset => "reset",
            .closed => "closed",
            .malformed => "malformed",
            .invalid => "invalid",
            .too_large => "too_large",
            .queue_full => "queue full",
            .no_response => "no response",
            .preamble_failed => "preamble failed",
            .timeout => "timeout",
        };
    }

    /// The kind of a colibri result that is not a response.
    pub fn of(result: client.Result) ErrorKind {
        return switch (result) {
            .refused => .refused,
            .reset => .reset,
            .closed => .closed,
            .malformed => .malformed,
            .invalid => .invalid,
            .too_large => .too_large,
            // The caller counts a response by its status, and reads no pending result.
            .response, .pending => unreachable,
        };
    }
};

test "design §11.1: each cause has a name of its own, with no quote" {
    const fields = @typeInfo(ErrorKind).@"enum".fields;
    inline for (fields, 0..) |first, index| {
        const text = ErrorKind.name(@enumFromInt(first.value));
        try std.testing.expect(text.len > 0 and std.mem.findScalar(u8, text, '"') == null);
        inline for (fields[index + 1 ..]) |second| {
            try std.testing.expect(!std.mem.eql(u8, text, ErrorKind.name(@enumFromInt(second.value))));
        }
    }
    try std.testing.expectEqual(ErrorKind.closed, ErrorKind.of(.closed));
    try std.testing.expectEqual(ErrorKind.too_large, ErrorKind.of(.too_large));
}
