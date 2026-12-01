//! The cognitive-complexity score behind CLAUDE.md's rule that a function stays at 15 or less.
//!
//! Run: `zig build lint`, which passes `--max 15`, build.zig and each source directory.
//!
//! The scorer is pepegrillo's. It scores every function and every `test` block, and prints one
//! line for each declaration over the threshold, as the Zig compiler prints an error.
const std = @import("std");
const pepegrillo = @import("pepegrillo");

pub fn main(init: std.process.Init) !void {
    return pepegrillo.complexity.main(init);
}
