//! The clock of the main thread: one of the two files that may read a clock (the determinism rule
//! of tools/lint.zig). The main thread reads the seconds since 1970 once, for the dates a TLS
//! trust judges, and sleeps between two reads of the workers' state. No instant of the plan comes
//! from here: each of those is a reading of a worker's loop.
const std = @import("std");
const builtin = @import("builtin");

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

/// The nanoseconds that the system's clock reads past the clock of the workers' loops, read once
/// when a ladder starts (decision 34 as amended). Rotor's loop reads `CLOCK_MONOTONIC` on Linux and
/// `CLOCK_MONOTONIC_RAW` on macOS, which Zig names `awake` and `boot` there.
pub fn real_minus_loop_ns(io: std.Io) i128 {
    const loop_clock: std.Io.Clock = if (builtin.os.tag.isDarwin()) .boot else .awake;
    const loop_ns = loop_clock.now(io).toNanoseconds();
    const real_ns = std.Io.Clock.real.now(io).toNanoseconds();
    return @as(i128, real_ns) - loop_ns;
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

test "decision 34: the system's clock reads past the loops' clock by more than 2025's seconds" {
    const offset_ns = real_minus_loop_ns(std.testing.io);
    try std.testing.expect(offset_ns > 1_735_689_600 * std.time.ns_per_s);
    // Two readings a moment apart differ by less than a second: the loops' clock moves as the
    // system's clock does.
    try std.testing.expect(@abs(real_minus_loop_ns(std.testing.io) - offset_ns) < std.time.ns_per_s);
}

test "decision 32: the awake clock never goes back, and a sleep moves it" {
    const before = awake_ms(std.testing.io);
    sleep_ms(std.testing.io, 2);
    try std.testing.expect(awake_ms(std.testing.io) >= before + 2);
}
