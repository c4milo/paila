//! The CPU time of the thread that calls: one of the two files that may read a clock (the
//! determinism rule of tools/lint.zig). A worker reads it at the start of its plan and at the end
//! of its drain, and the difference says how much of the run it worked (docs/design.md §9).
const std = @import("std");
const builtin = @import("builtin");

const ns_per_s: u64 = 1_000_000_000;

/// The nanoseconds this thread has run, in user space and in the kernel. The kernel counts no
/// softirq time in it (docs/design.md §9).
pub fn thread_ns() u64 {
    if (builtin.os.tag == .linux) {
        var time: std.os.linux.timespec = undefined;
        const answer = std.os.linux.clock_gettime(.THREAD_CPUTIME_ID, &time);
        std.debug.assert(answer == 0);
        return @as(u64, @intCast(time.sec)) * ns_per_s + @as(u64, @intCast(time.nsec));
    }
    var time: std.c.timespec = undefined;
    std.debug.assert(std.c.clock_gettime(.THREAD_CPUTIME_ID, &time) == 0);
    return @as(u64, @intCast(time.sec)) * ns_per_s + @as(u64, @intCast(time.nsec));
}

/// Sets this thread's timer slack to one nanosecond, so a timed wait in the kernel ends at its
/// instant and not up to 50 µs later. Linux alone has the setting.
pub fn set_timer_slack() void {
    if (builtin.os.tag != .linux) return;
    _ = std.os.linux.prctl(@intFromEnum(std.os.linux.PR.SET_TIMERSLACK), 1, 0, 0, 0);
}

test "design §9: a thread's CPU time rises as the thread works" {
    const before = thread_ns();
    var sum: u64 = 0;
    for (0..2_000_000) |index| sum +%= index *% index;
    std.mem.doNotOptimizeAway(sum);
    const after = thread_ns();
    try std.testing.expect(after > before);
    set_timer_slack();
}
