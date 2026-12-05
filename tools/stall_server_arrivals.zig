//! What `stall_server --arrivals <file>` keeps: the instant and the connection of each request
//! that the server answers, in memory that the server owns, and the file it writes of them when
//! a signal ends it. bench/compare/arrivals.py reads the file.
//!
//! The file holds two u64, the count of arrivals and the count that the server did not keep, and
//! then two u64 for each arrival, its instant and its connection. Each number has the machine's
//! byte order.
const std = @import("std");
const assert = std.debug.assert;

/// The arrivals a server keeps: 400,000 req/s for 10 s.
pub const arrivals_max = 4_000_000;
/// The most calls of `write` for one part of the file: each call writes some bytes or ends.
const write_calls_max = 64;

/// One request: the awake clock's instant when its route starts, in nanoseconds, and its
/// connection, as the 64 bits of colibri's handle.
pub const Arrival = extern struct {
    time_ns: u64,
    connection: u64,
};

/// The count of what a server keeps. The arrivals are in the caller's memory, in the order of
/// the routes.
pub const Arrivals = struct {
    /// The file's descriptor, or -1 with no `--arrivals`.
    fd: std.posix.fd_t,
    /// The arrivals kept, and those past the memory's end, which the server did not keep.
    len: u64,
    lost: u64,

    /// Keeps one arrival, or counts it as lost when `memory` is full. The entry is whole before
    /// `len` counts it, so a signal between the two writes a whole file.
    pub fn keep(kept: *Arrivals, memory: []Arrival, now_ns: i96, connection: u64) void {
        assert(kept.len <= memory.len);
        assert(now_ns >= 0);
        if (kept.len == memory.len) {
            kept.lost += 1;
            return;
        }
        memory[kept.len] = .{ .time_ns = @intCast(now_ns), .connection = connection };
        kept.len += 1;
    }

    /// Writes the file: the two counts, and then each arrival kept. It calls `write` alone, which
    /// a signal's handler may call (POSIX.1-2017 §2.4.3).
    pub fn write_out(kept: *const Arrivals, memory: []const Arrival) void {
        assert(kept.fd >= 0);
        assert(kept.len <= memory.len);
        const counts = [2]u64{ kept.len, kept.lost };
        write_all(kept.fd, std.mem.asBytes(&counts));
        write_all(kept.fd, std.mem.sliceAsBytes(memory[0..kept.len]));
    }
};

/// Writes each byte, in `write_calls_max` calls at most. A file on a disk takes each byte in one.
fn write_all(fd: std.posix.fd_t, bytes: []const u8) void {
    var written: usize = 0;
    for (0..write_calls_max) |_| {
        if (written == bytes.len) return;
        const result = std.posix.system.write(fd, bytes.ptr + written, bytes.len - written);
        switch (std.posix.errno(result)) {
            .SUCCESS => written += @intCast(result),
            .INTR => {},
            else => return,
        }
    }
}

test "an arrival past the memory's end counts as lost" {
    var memory: [2]Arrival = undefined;
    var kept: Arrivals = .{ .fd = -1, .len = 0, .lost = 0 };
    kept.keep(&memory, 10, 7);
    kept.keep(&memory, 20, 8);
    try std.testing.expectEqual(@as(u64, 2), kept.len);
    try std.testing.expectEqual(@as(u64, 0), kept.lost);
    kept.keep(&memory, 30, 9);
    kept.keep(&memory, 40, 9);
    try std.testing.expectEqual(@as(u64, 2), kept.len);
    try std.testing.expectEqual(@as(u64, 2), kept.lost);
    try std.testing.expectEqual(Arrival{ .time_ns = 10, .connection = 7 }, memory[0]);
    try std.testing.expectEqual(Arrival{ .time_ns = 20, .connection = 8 }, memory[1]);
}

test "the file holds the counts and then each arrival kept" {
    var pipe: [2]std.posix.fd_t = undefined;
    try std.testing.expectEqual(std.posix.E.SUCCESS, std.posix.errno(std.posix.system.pipe(&pipe)));
    defer _ = std.posix.system.close(pipe[0]);
    const memory = [3]Arrival{ .{ .time_ns = 10, .connection = 7 }, .{ .time_ns = 20, .connection = 8 }, .{ .time_ns = 0, .connection = 0 } };
    const kept: Arrivals = .{ .fd = pipe[1], .len = 2, .lost = 5 };
    kept.write_out(&memory);
    _ = std.posix.system.close(pipe[1]);
    var numbers: [7]u64 = undefined;
    const bytes = try std.posix.read(pipe[0], std.mem.asBytes(&numbers));
    try std.testing.expectEqual(6 * @sizeOf(u64), bytes);
    try std.testing.expectEqualSlices(u64, &.{ 2, 5, 10, 7, 20, 8 }, numbers[0..6]);
}
