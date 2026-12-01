//! The memory of a run (decision 14): the main thread maps each piece once, at the start, from the
//! counts on the command line. This is the one file under `src/` that names an allocator (the heap
//! rule of tools/lint.zig). Nothing allocates after the plan starts, and the pieces stay mapped
//! until the process ends.
const std = @import("std");

const pages = std.heap.page_allocator;

pub const Error = error{OutOfMemory};

/// Room for `len` values of `T`.
pub fn slice(comptime T: type, len: usize) Error![]T {
    return pages.alloc(T, len);
}

/// Room for one value of `T`.
pub fn one(comptime T: type) Error!*T {
    return &(try slice(T, 1))[0];
}

/// `len` bytes at `alignment`, for a Rotor loop.
pub fn aligned(comptime alignment: std.mem.Alignment, len: usize) Error![]align(alignment.toByteUnits()) u8 {
    return pages.alignedAlloc(u8, alignment, len);
}

test "decision 14: each piece is mapped at its type's alignment" {
    const Wide = struct { value: u64 align(64) };
    const wide = try slice(Wide, 3);
    try std.testing.expectEqual(3, wide.len);
    try std.testing.expect(@intFromPtr(wide.ptr) % 64 == 0);
    const bytes = try aligned(.fromByteUnits(4096), 100);
    try std.testing.expect(@intFromPtr(bytes.ptr) % 4096 == 0);
    (try one(u32)).* = 7;
}
