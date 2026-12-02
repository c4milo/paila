//! The core a worker's thread is held to, when `--cpus` names one (docs/decisions.md, decision
//! 22). Linux alone holds a thread to a core. The main thread asks `allowed` for each core
//! before it starts a worker, and the worker's own thread calls `pin` first.
const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;

/// The process's own id in each affinity call: the calling thread.
const calling_thread: linux.pid_t = 0;

/// The cores an affinity set holds: 1,024 on Linux.
pub const cores_max: u32 = if (builtin.os.tag == .linux) @bitSizeOf(linux.cpu_set_t) else 0;

/// Whether the system holds a thread to a core at all.
pub const supported = builtin.os.tag == .linux;

/// Whether the calling thread may run on `core`. False on a system that holds no thread to a
/// core, and for a core past the set.
pub fn allowed(core: u16) bool {
    if (!supported or core >= cores_max) return false;
    const set = std.posix.sched_getaffinity(calling_thread) catch return false;
    return bit_of(&set, core);
}

/// Holds the calling thread to `core`.
pub fn pin(core: u16) error{CoreRefused}!void {
    if (!supported or core >= cores_max) return error.CoreRefused;
    var set: linux.cpu_set_t = @splat(0);
    set[core / @bitSizeOf(usize)] = @as(usize, 1) << @intCast(core % @bitSizeOf(usize));
    linux.sched_setaffinity(calling_thread, &set) catch return error.CoreRefused;
}

/// The cores that the calling thread may run on: the whole machine's with no limit set.
pub fn cores_allowed() u32 {
    if (!supported) return @intCast(std.Thread.getCpuCount() catch 1);
    const set = std.posix.sched_getaffinity(calling_thread) catch return 1;
    var count: u32 = 0;
    for (set) |word| count += @popCount(word);
    return @max(count, 1);
}

fn bit_of(set: *const linux.cpu_set_t, core: u16) bool {
    return (set[core / @bitSizeOf(usize)] >> @intCast(core % @bitSizeOf(usize))) & 1 == 1;
}

test "decision 22: a thread held to a core runs on that core alone, and a core past the set is refused" {
    if (!supported) return error.SkipZigTest;
    const before = try std.posix.sched_getaffinity(calling_thread);
    defer linux.sched_setaffinity(calling_thread, &before) catch {};
    // The first core that the test may run on.
    var first: u16 = 0;
    while (!allowed(first)) first += 1;
    try pin(first);
    const held = try std.posix.sched_getaffinity(calling_thread);
    var count: u32 = 0;
    for (held) |word| count += @popCount(word);
    try std.testing.expectEqual(1, count);
    try std.testing.expect(allowed(first));
    try std.testing.expectEqual(1, cores_allowed());
    try std.testing.expectError(error.CoreRefused, pin(@intCast(cores_max)));
    try std.testing.expect(!allowed(@intCast(cores_max)));
}
