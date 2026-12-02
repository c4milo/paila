//! paila's lint: the rules of CLAUDE.md that a parser and a line scanner can check.
//!
//! Run: `zig build lint`, which passes no `--rule`, so every rule registered here runs.
//!
//! The driver and each rule are pepegrillo's. This file holds paila's configuration of each rule.
//! A finding prints as the Zig compiler prints an error:
//!
//!     path:line:column: error: [rule-name] message
//!
//! This tool is developer tooling. The program never links it, so it may allocate and read files.
const std = @import("std");
const pepegrillo = @import("pepegrillo");
const lint = pepegrillo.lint;
const rules = lint.rules;

const zig_files = &.{lint.paths.zig_extension};

/// The one file that maps memory: the main thread maps each worker's memory once, at the start
/// (decision 14).
const memory_file = "src/paila/memory.zig";

/// The files that may read a clock or a random source. The main thread reads the seconds since
/// 1970 once, for the TLS values, and sleeps a second between progress lines. A worker reads its
/// own CPU time. The TLS sessions draw from the system's entropy. Each other instant is a value
/// that a caller passes (docs/design.md §3).
const clock_files = &.{ "src/paila/system_clock.zig", "src/worker/cpu_time.zig", "src/paila/entropy.zig" };

/// heap: nothing under `src/` names an allocator, but the file that maps the memory.
const heap = rules.forbidden_references.Rule(.{
    .name = "heap",
    .scope = .{ .extensions = zig_files, .include_directories = &.{"src"}, .exclude_paths = &.{memory_file} },
    .prefixes = &.{
        "std.heap",
        "std.testing.allocator",
        "std.testing.allocator_instance",
        "std.testing.failing_allocator",
        "std.testing.FailingAllocator",
    },
    .parameter_check = .{ .type_segment = "Allocator", .description = "an allocator parameter" },
    .reason = "paila maps its memory once, at the start (decision 14)",
});

/// determinism: no clock and no random source under `src/`, but in the files that `clock_files`
/// names. The names are colibri's list for Zig 0.16.
const determinism = rules.forbidden_references.Rule(.{
    .name = "determinism",
    .scope = .{ .extensions = zig_files, .include_directories = &.{"src"}, .exclude_paths = clock_files },
    .prefixes = &.{
        "std.time",         "std.Random",           "std.crypto.random",
        "std.Io.Clock",     "std.Io.Timestamp.now", "Io.Clock",
        "Io.Timestamp.now",
    },
    .callee_names = &.{
        "fromNow",    "untilNow",    "durationFromNow",   "toClock",
        "toDeadline", "toTimestamp", "toDurationFromNow", "randomSecure",
    },
    .reason = "an instant is a value that the caller passes (docs/design.md §3)",
});

/// unbounded-loop: a `while (true)` breaks on a named limit.
const unbounded_loop = rules.unbounded_loop.Rule(.{
    .scope = .{ .extensions = zig_files, .include_directories = &.{"src"} },
    .forever = .unless_bounded_break,
    .bound = .{ .segments = &.{"constants"}, .last_segment_suffixes = &.{"_max"} },
});

/// relative-import: a file imports another module by the name build/modules.zig gives it.
const relative_import = rules.relative_import.Rule(.{
    .scope = .{ .extensions = zig_files, .include_directories = &.{"src"} },
    .mode = .leaves_subsystem,
});

/// markdown: each Markdown file renders on GitHub as written.
const markdown = rules.markdown.Rule(.{
    .scope = .{ .extensions = &.{".md"} },
    .pseudo_list_item = true,
    .fence_language = true,
    .table_columns = true,
    .trailing_whitespace = true,
});

/// file-length: a hand-written file holds 500 lines at most, its tests included.
const file_length = rules.file_length.Rule(.{
    .scope = .{ .extensions = &.{ ".zig", ".sh" }, .include_directories = &.{ "src", "tools", "build" } },
    .message_suffix = "; split the file",
});

/// magic-numbers: a number over 1 has a name. A `constants.zig` is where the names are, and a
/// `_test` file states the numbers that it checks.
const magic_numbers = rules.magic_numbers.Rule(.{
    .scope = .{
        .extensions = zig_files,
        .include_directories = &.{"src"},
        .exclude_basenames = &.{"constants.zig"},
        .exclude_stem_segment = "_test",
    },
});

/// static-alignment: a global of a struct type states its alignment, which Zig 0.16's own
/// x86-64 backend needs to place it right.
const static_alignment = rules.static_alignment.Rule(.{
    .scope = .{ .extensions = zig_files, .include_directories = &.{ "src", "tools" } },
});

/// global-state: no `var` that every thread shares. A worker's state is its own.
const global_state = rules.global_state.Rule(.{
    .scope = .{ .extensions = zig_files, .include_directories = &.{"src"}, .exclude_stem_segment = "_test" },
});

const registered = .{
    heap,
    determinism,
    unbounded_loop,
    relative_import,
    markdown,
    file_length,
    magic_numbers,
    static_alignment,
    global_state,
};

const Linter = lint.Linter(registered);

pub fn main(init: std.process.Init) !void {
    return Linter.main(init);
}

const testing = std.testing;

test "the registered rules are the rules CLAUDE.md names" {
    const expected = [_][]const u8{
        "heap",        "determinism",   "unbounded-loop",   "relative-import", "markdown",
        "file-length", "magic-numbers", "static-alignment", "global-state",
    };
    try testing.expectEqual(expected.len, Linter.count);
    inline for (registered, 0..) |rule, index| {
        try testing.expectEqualStrings(expected[index], rule.name);
    }
}

test "the heap rule reads src but the file that maps the memory" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const source: [:0]const u8 = "const std = @import(\"std\");\nconst page = std.heap.page_allocator;\n";
    try testing.expectEqual(1, (try lint.harness.run(arena, heap, "src/worker/worker.zig", source)).len);
    try testing.expectEqual(0, (try lint.harness.run(arena, heap, memory_file, source)).len);
}

test "the determinism rule refuses a clock outside the files that may read one" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const source: [:0]const u8 = "const std = @import(\"std\");\nconst clock = std.time.Instant;\n";
    try testing.expectEqual(1, (try lint.harness.run(arena, determinism, "src/plan/schedule.zig", source)).len);
    try testing.expectEqual(0, (try lint.harness.run(arena, determinism, "src/worker/cpu_time.zig", source)).len);
}
