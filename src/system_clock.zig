//! The clock of the main thread: one of the two files that may read a clock (the determinism rule
//! of tools/lint.zig). The main thread reads the seconds since 1970 once, for the dates a TLS
//! trust judges, and sleeps between two reads of the workers' state. No instant of the plan comes
//! from here: each of those is a reading of a worker's loop.
const std = @import("std");

/// The seconds since 1970-01-01T00:00:00Z.
pub fn unix_seconds(io: std.Io) u64 {
    const seconds = std.Io.Clock.real.now(io).toSeconds();
    return @intCast(@max(seconds, 0));
}

/// The milliseconds of the clock that counts while the system is awake. Only the seconds that the
/// progress shows while the preambles run read it (decision 32).
pub fn awake_ms(io: std.Io) u64 {
    const ns = std.Io.Clock.awake.now(io).toNanoseconds();
    return @intCast(@divTrunc(@max(ns, 0), std.time.ns_per_ms));
}

/// Sleeps `ms` milliseconds. A sleep that the system cuts short is no error: the caller reads
/// the workers' state again.
pub fn sleep_ms(io: std.Io, ms: u64) void {
    io.sleep(.fromMilliseconds(@intCast(ms)), .awake) catch {};
}

test "the seconds since 1970 are past the year 2025" {
    try std.testing.expect(unix_seconds(std.testing.io) > 1_735_689_600);
    sleep_ms(std.testing.io, 1);
}

test "decision 32: the awake clock never goes back, and a sleep moves it" {
    const before = awake_ms(std.testing.io);
    sleep_ms(std.testing.io, 2);
    try std.testing.expect(awake_ms(std.testing.io) >= before + 2);
}
