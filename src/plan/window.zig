//! One worker's window (docs/design.md §6): the requests it may have in flight at once, counted
//! for each connection. A connection of h11 holds one request, and one of h2 or h3 holds `-s`
//! streams. The worker hands a connection no more than the window allows, so colibri holds no
//! request that the tool does not count.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");

pub const Window = struct {
    /// The requests in flight on each connection. The caller owns the memory.
    in_flight: []u16,
    /// The requests one connection holds at once.
    streams: u16,
    /// The connection the next search starts at, so the connections take requests in turn.
    cursor: u32,
    /// The sum of `in_flight`.
    total: u32,

    pub fn init(in_flight: []u16, streams: u16) Window {
        assert(in_flight.len > 0 and in_flight.len <= constants.connections_max);
        assert(streams > 0);
        @memset(in_flight, 0);
        return .{ .in_flight = in_flight, .streams = streams, .cursor = 0, .total = 0 };
    }

    /// The requests the window allows in flight at once.
    pub fn capacity(window: *const Window) u32 {
        return @as(u32, @intCast(window.in_flight.len)) * window.streams;
    }

    pub fn full(window: *const Window) bool {
        assert(window.total <= window.capacity());
        return window.total == window.capacity();
    }

    /// Takes a free stream and returns its connection, or null when the window is full. The
    /// search starts after the connection that took the last request.
    pub fn take(window: *Window) ?u32 {
        if (window.full()) return null;
        const connections: u32 = @intCast(window.in_flight.len);
        for (0..connections) |step| {
            const connection = (window.cursor + @as(u32, @intCast(step))) % connections;
            if (window.in_flight[connection] == window.streams) continue;
            window.in_flight[connection] += 1;
            window.total += 1;
            window.cursor = (connection + 1) % connections;
            return connection;
        }
        unreachable;
    }

    /// Frees one stream of `connection`, whose request ended.
    pub fn give_back(window: *Window, connection: u32) void {
        assert(window.in_flight[connection] > 0);
        window.in_flight[connection] -= 1;
        window.total -= 1;
    }
};

const testing = std.testing;

test "design §6: the connections take requests in turn" {
    var in_flight: [3]u16 = undefined;
    var window = Window.init(&in_flight, 2);
    try testing.expectEqual(6, window.capacity());
    for ([_]u32{ 0, 1, 2, 0, 1, 2 }) |expected| try testing.expectEqual(expected, window.take().?);
    try testing.expect(window.full());
    try testing.expectEqual(null, window.take());
}

test "design §6: a freed stream is the one the next request takes" {
    var in_flight: [3]u16 = undefined;
    var window = Window.init(&in_flight, 1);
    for (0..3) |_| _ = window.take().?;
    window.give_back(1);
    try testing.expect(!window.full());
    try testing.expectEqual(1, window.take().?);
    try testing.expectEqual(null, window.take());
    window.give_back(0);
    window.give_back(2);
    try testing.expectEqual(1, window.total);
    // The search goes on from the connection after the last one taken.
    try testing.expectEqual(2, window.take().?);
    try testing.expectEqual(0, window.take().?);
}
