//! The memory of a run (decision 14): the main thread maps each piece once, at the start, from the
//! counts on the command line. This is the one file under `src/` that names an allocator (the heap
//! rule of tools/lint.zig). Nothing allocates after the plan starts, and the pieces stay mapped
//! until the process ends.
//!
//! Each piece comes from `rawAlloc`, which writes no byte. `alloc` fills each byte it returns with
//! 0xAA in a safe build, which writes every page of each connection's client at the start, the
//! pages that a run never uses too (decision 14 as amended). Each piece's owner writes what it
//! reads, so no byte of a piece is read before a write.
const std = @import("std");

const pages = std.heap.page_allocator;

pub const Error = error{OutOfMemory};

/// Memory for `len` values of `T`, which no pass has written.
pub fn slice(comptime T: type, len: usize) Error![]T {
    if (len == 0) return &.{};
    const len_bytes = std.math.mul(usize, @sizeOf(T), len) catch return error.OutOfMemory;
    const bytes = pages.rawAlloc(len_bytes, .of(T), @returnAddress()) orelse return error.OutOfMemory;
    const values: [*]T = @ptrCast(@alignCast(bytes));
    return values[0..len];
}

/// Memory for one value of `T`.
pub fn one(comptime T: type) Error!*T {
    return &(try slice(T, 1))[0];
}

/// `len` bytes at `alignment`, for a Rotor loop, which no pass has written.
pub fn aligned(comptime alignment: std.mem.Alignment, len: usize) Error![]align(alignment.toByteUnits()) u8 {
    if (len == 0) return &.{};
    const bytes = pages.rawAlloc(len, alignment, @returnAddress()) orelse return error.OutOfMemory;
    return @as([*]align(alignment.toByteUnits()) u8, @alignCast(bytes))[0..len];
}

test "decision 14: each piece is mapped at its type's alignment" {
    const Wide = struct { value: u64 align(64) };
    const wide = try slice(Wide, 3);
    try std.testing.expectEqual(3, wide.len);
    try std.testing.expect(@intFromPtr(wide.ptr) % 64 == 0);
    const bytes = try aligned(.fromByteUnits(4096), 100);
    try std.testing.expect(@intFromPtr(bytes.ptr) % 4096 == 0);
    (try one(u32)).* = 7;
    try std.testing.expectEqual(0, (try slice(u64, 0)).len);
}

test "decision 14 as amended: a piece holds the kernel's zeros, so no pass wrote its pages" {
    // A fresh mapping reads zero until a write. `alloc` would read 0xAA in a safe build.
    const piece = try slice(u8, 3 * std.heap.page_size_min);
    for (piece) |byte| try std.testing.expectEqual(0, byte);
    const loop = try aligned(.fromByteUnits(4096), 2 * std.heap.page_size_min);
    for (loop) |byte| try std.testing.expectEqual(0, byte);
}
