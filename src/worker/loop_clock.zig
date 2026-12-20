//! The clock of the worker's loop, read again after a tick that returned events: one of the files
//! that may read a clock (the determinism rule of tools/lint.zig). A tick that did not wait gives
//! `now_ns` the reading at its start, before the system call that returns its events, so the end
//! of each response that the cycle completes takes this reading (decision 36).
const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const linux = std.os.linux;
const constants = @import("constants.zig");

/// Rotor reads through libc on a Linux target that links libc, as this file does. libc calls the
/// vDSO, where Zig's own `clock_gettime` makes a system call under libc (Rotor's
/// `linux_shared_clock.zig`).
const read_through_libc = builtin.os.tag == .linux and builtin.link_libc;

/// The nanoseconds of the clock that Rotor's loop reads: `CLOCK_MONOTONIC` on Linux, and
/// `CLOCK_MONOTONIC_RAW` on macOS. The end of a response less its planned instant then subtracts
/// two readings of one clock.
pub fn now_ns() u64 {
    if (comptime builtin.os.tag.isDarwin()) {
        const now = clock_gettime_nsec_np(.MONOTONIC_RAW);
        // It answers 0 only for a clock that it does not know, and it knows this one.
        assert(now != 0);
        return now;
    }
    if (comptime builtin.os.tag != .linux) @compileError("Rotor's loop runs on Linux and macOS");
    var now: linux.timespec = undefined;
    if (read_through_libc) {
        assert(std.c.clock_gettime(.MONOTONIC, &now) == 0);
    } else {
        assert(linux.errno(linux.clock_gettime(.MONOTONIC, &now)) == .SUCCESS);
    }
    assert(now.sec >= 0);
    return @as(u64, @intCast(now.sec)) * constants.ns_per_s + @as(u64, @intCast(now.nsec));
}

/// Darwin's `clock_gettime_nsec_np`, which Zig's standard library does not declare.
extern "c" fn clock_gettime_nsec_np(clock: std.c.clockid_t) u64;

test "decision 36: the reading is the clock of Rotor's loop" {
    // `system_clock.zig` reads the loop's clock through `std.Io` by these names.
    const loop_clock: std.Io.Clock = if (builtin.os.tag.isDarwin()) .boot else .awake;
    const before = now_ns();
    const between: u64 = @intCast(loop_clock.now(std.testing.io).toNanoseconds());
    const after = now_ns();
    try std.testing.expect(before <= between);
    try std.testing.expect(between <= after);
}
