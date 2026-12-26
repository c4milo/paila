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
const memory_file = "src/memory.zig";

/// The files that may read a clock or a random source. The main thread reads the seconds since
/// 1970 once, for the TLS values, and sleeps a second between progress lines. A worker reads its
/// own CPU time, and its loop's clock again after a tick that returned events, for the end of
/// each response (decision 36). The TLS sessions draw from the system's entropy. Each other
/// instant is a value that a caller passes (docs/design.md §3).
const clock_files = &.{
    "src/system_clock.zig",
    "src/worker/cpu_time.zig",
    "src/worker/loop_clock.zig",
    "src/entropy.zig",
};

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
/// names. The names are colibri's list for Zig 0.16, and the calls that read a clock through libc
/// or Linux, as `std.c.clock_gettime`, which no prefix of that list names.
const determinism = rules.forbidden_references.Rule(.{
    .name = "determinism",
    .scope = .{ .extensions = zig_files, .include_directories = &.{"src"}, .exclude_paths = clock_files },
    .prefixes = &.{
        "std.time",         "std.Random",           "std.crypto.random",
        "std.Io.Clock",     "std.Io.Timestamp.now", "Io.Clock",
        "Io.Timestamp.now",
    },
    .callee_names = &.{
        "fromNow",       "untilNow",              "durationFromNow",   "toClock",
        "toDeadline",    "toTimestamp",           "toDurationFromNow", "randomSecure",
        "clock_gettime", "clock_gettime_nsec_np",
    },
    .reason = "an instant is a value that the caller passes (docs/design.md §3)",
});

/// unbounded-loop: a `while (true)` breaks on a named limit.
const unbounded_loop = rules.unbounded_loop.Rule(.{
    .scope = .{ .extensions = zig_files, .include_directories = &.{"src"} },
    .forever = .unless_bounded_break,
    .bound = .{ .segments = &.{"constants"}, .last_segment_suffixes = &.{"_max"} },
});

/// relative-import: a file imports another module by the name build/modules.zig gives it. A file
/// of the program, directly in `src/`, imports a file beside it by its bare name alone
/// (`lint_import.zig`).
const relative_import = @import("lint_import.zig").Rule(rules.relative_import.Rule(.{
    .scope = .{ .extensions = zig_files, .include_directories = &.{"src"} },
    .mode = .leaves_subsystem,
}));

/// markdown: each Markdown file renders on GitHub as written.
const markdown = rules.markdown.Rule(.{
    .scope = .{ .extensions = &.{".md"} },
    .pseudo_list_item = true,
    .fence_language = true,
    .table_columns = true,
    .trailing_whitespace = true,
});

/// file-length: a hand-written file holds 500 lines at most, its tests included. The scripts of
/// `tools/` keep the limit too: the checks in Python and the walkthrough's page.
const file_length = rules.file_length.Rule(.{
    .scope = .{
        .extensions = &.{ ".zig", ".sh", ".py", ".js", ".css", ".html" },
        .include_directories = &.{ "src", "tools", "build" },
    },
    .message_suffix = "; split the file",
});

/// defer-order: a cleanup is registered before a statement that can fail, or what the block took
/// above it is never released.
const defer_order = rules.defer_order.Rule(.{
    .scope = .{ .extensions = zig_files, .include_directories = &.{ "src", "tools" } },
});

/// unreleased-acquire: a socket that a block opens is closed on each path that leaves it.
const unreleased_acquire = rules.unreleased_acquire.Rule(.{
    .scope = .{ .extensions = zig_files, .include_directories = &.{ "src", "tools" } },
    .acquire_prefixes = &.{"open_socket"},
});

/// undefined-fill: a safe build fills a local array set to `undefined` on each call, so an array
/// on a path that runs for each request costs a fill each time. A file's tests begin at its
/// `const testing = std.testing;`.
const undefined_fill = rules.undefined_fill.Rule(.{
    .scope = .{ .extensions = zig_files, .include_directories = &.{"src"}, .exclude_stem_segment = "_test" },
    .stop_at_testing_import = true,
    // Each runs once a run: the start reads the command line, and the report writes each count.
    .allowed = &.{
        .{ .path = "src/main.zig", .variable = "out_buffer" },
        .{ .path = "src/main.zig", .variable = "err_buffer" },
        .{ .path = "src/main.zig", .variable = "given" },
        .{ .path = "src/report/report_format.zig", .variable = "digits" },
        .{ .path = "src/report/report_terminal.zig", .variable = "buffer" },
        .{ .path = "src/report/report_ladder.zig", .variable = "buffer" },
    },
});

/// denied-words: no marker of unfinished work, in the code, the scripts or the documents.
const denied_words = rules.denied_words.Rule(.{
    .scope = .{
        .extensions = &.{ ".zig", ".md", ".sh", ".py", ".js" },
        // This file names the words to deny them.
        .exclude_paths = &.{"tools/lint.zig"},
    },
    .words = &.{ "TODO", "FIXME", "XXX", "HACK" },
    .word_label = "unresolved marker",
});

/// kept-options-pointer: an `init` copies what it keeps of a `*const` options parameter, so the
/// caller's options may go out of scope after it.
const kept_options_pointer = rules.kept_options_pointer.Rule(.{
    .scope = .{ .extensions = zig_files, .include_directories = &.{"src"} },
});

/// type-function-suffix: a public function that returns a type is named for its thing, never
/// `...Of`.
const type_function_suffix = rules.type_function_suffix.Rule(.{
    .scope = .{ .extensions = zig_files, .include_directories = &.{ "src", "tools" } },
});

/// slow-std: no `std.mem.copyForwards` or `std.mem.copyBackwards`, which copy one byte a step in
/// Zig 0.16; `@memmove` in their place.
const slow_std = rules.slow_std.Rule(.{
    .scope = .{ .extensions = zig_files, .include_directories = &.{ "src", "tools" } },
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

/// standard-terms: a name uses the term that programmers already know, such as `idle_timeout_ns`
/// and not `silence_ns`. The rule holds the list of words.
const standard_terms = rules.standard_terms.Rule(.{ .scope = .{ .extensions = zig_files } });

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
    defer_order,
    unreleased_acquire,
    undefined_fill,
    denied_words,
    kept_options_pointer,
    type_function_suffix,
    slow_std,
    standard_terms,
};

const Linter = lint.Linter(registered);

pub fn main(init: std.process.Init) !void {
    return Linter.main(init);
}

const testing = std.testing;

test "the registered rules are the rules CLAUDE.md names" {
    const expected = [_][]const u8{
        "heap",               "determinism",    "unbounded-loop",   "relative-import",      "markdown",
        "file-length",        "magic-numbers",  "static-alignment", "global-state",         "defer-order",
        "unreleased-acquire", "undefined-fill", "denied-words",     "kept-options-pointer", "type-function-suffix",
        "slow-std",           "standard-terms",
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
