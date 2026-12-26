//! `zig build lint`: the cognitive-complexity score, then the rules of tools/lint.zig over the
//! tree, then the same rules over a canary tree. build.zig stays short (CLAUDE.md, Layout), so
//! the steps are made here.
//!
//! A clean tree cannot show that a rule runs: a run that dropped a rule passes a tree that the
//! rule would have passed. The canary tree shows it. It holds one violation of each rule, and the
//! lint must exit 1 over it and print each rule of `canary_rules`. The complexity score has a
//! canary of its own: a function that scores one over the threshold.
const std = @import("std");

/// The cognitive-complexity threshold of CLAUDE.md (Conventions). Never raised: a function over
/// it is split.
const cognitive_complexity_max = "15";

/// Every rule the canary must see reported: every rule tools/lint.zig registers.
const canary_rules = [_][]const u8{
    "heap",               "determinism",    "unbounded-loop",   "relative-import",      "markdown",
    "file-length",        "magic-numbers",  "static-alignment", "global-state",         "defer-order",
    "unreleased-acquire", "undefined-fill", "denied-words",     "kept-options-pointer", "type-function-suffix",
    "slow-std",           "standard-terms",
};

/// The most lines a hand-written file may hold (tools/lint.zig, file-length).
const file_length_lines_max = 500;

/// One violation of each Zig rule under `src/`, then enough comment lines to pass the file-length
/// limit.
const canary_source =
    \\const std = @import("std");
    \\const other = @import("/canary/other.zig");
    \\const Pair = struct { first: u64, second: u64 };
    \\var pair: Pair = undefined;
    \\var shared: u32 = 0;
    \\pub fn canary(allocator: std.mem.Allocator) !void {
    \\    _ = allocator;
    \\    _ = std.time;
    \\    while (true) {}
    \\    var buffer: [4096]u8 = undefined;
    \\    _ = &buffer;
    \\}
    \\const Options = struct { size: u32 };
    \\const Kept = struct { options: *const Options };
    \\pub fn init(kept: *Kept, options: *const Options) void {
    \\    kept.options = options;
    \\}
    \\pub fn ListOf(comptime T: type) type {
    \\    return []T;
    \\}
    \\pub fn copied(target: []u8, source: []const u8) void {
    \\    std.mem.copyForwards(u8, target, source);
    \\}
    \\const silence_ns = 1;
    \\pub fn opened() !void {
    \\    const socket = try other.open_socket();
    \\    try other.send(socket);
    \\}
    \\pub fn ordered() !void {
    \\    try other.step();
    \\    defer release_all();
    \\}
    \\
    // The marker of unfinished work, spelled in two halves so this file holds no such word.
++ "// " ++ "TO" ++ "DO: the denied-words rule refuses this line.\n" ++ "//\n" ** file_length_lines_max;

/// A function that scores one over `cognitive_complexity_max`: five nested `if`s score
/// 1 + 2 + 3 + 4 + 5, and the sixth scores 1.
const canary_complex_source =
    \\pub fn canary(a: bool, b: bool, c: bool, d: bool, e: bool, f: bool) u32 {
    \\    if (a) {
    \\        if (b) {
    \\            if (c) {
    \\                if (d) {
    \\                    if (e) return 5;
    \\                }
    \\            }
    \\        }
    \\    }
    \\    if (f) return 1;
    \\    return 0;
    \\}
    \\
;

/// A fence with no language, which the markdown rule refuses.
const canary_markdown =
    \\# canary
    \\
    \\```
    \\code
    \\```
    \\
;

/// The folder of the walkthrough's media, which the rules skip.
const media_directory = "media";

pub const Options = struct {
    /// Every directory the complexity score reads, beside build.zig itself.
    source_directories: []const []const u8,
    /// Every directory the rules read.
    rule_directories: []const []const u8,
    /// Every single file the rules read beside those directories.
    rule_files: []const []const u8,
    /// The complexity tool and the lint driver, each built on pepegrillo.
    complexity: *std.Build.Step.Compile,
    rules: *std.Build.Step.Compile,
};

pub fn add(b: *std.Build, options: Options) *std.Build.Step {
    const complexity_run = b.addRunArtifact(options.complexity);
    complexity_run.addArgs(&.{ "--max", cognitive_complexity_max });
    complexity_run.addFileArg(b.path("build.zig"));
    for (options.source_directories) |directory| complexity_run.addDirectoryArg(b.path(directory));

    const complexity_canary = b.addWriteFiles();
    const complexity_canary_run = b.addRunArtifact(options.complexity);
    complexity_canary_run.addArgs(&.{ "--max", cognitive_complexity_max });
    complexity_canary_run.addFileArg(complexity_canary.add("canary.zig", canary_complex_source));
    complexity_canary_run.expectExitCode(1);
    complexity_canary_run.addCheck(.{ .expect_stdout_match = "scored 16 (max 15)" });
    complexity_canary_run.step.dependOn(&complexity_run.step);

    const tree_run = b.addRunArtifact(options.rules);
    // docs/media holds the walkthrough's MP4 and its still, which no rule reads, and the driver
    // refuses a file past its size as unreadable.
    tree_run.addArgs(&.{ "--skip-directory", media_directory });
    for (options.rule_directories) |directory| tree_run.addDirectoryArg(b.path(directory));
    for (options.rule_files) |file| tree_run.addFileArg(b.path(file));
    tree_run.step.dependOn(&complexity_canary_run.step);

    const tree = b.addWriteFiles();
    _ = tree.add("src/canary/canary.zig", canary_source);
    _ = tree.add("docs/canary.md", canary_markdown);
    // A file of the program that reaches into a module's folder by its path.
    _ = tree.add("src/canary_program.zig", "const worker = @import(\"worker/worker.zig\");\n");
    // A script one line over the limit: file-length reads the scripts of `tools/` too.
    _ = tree.add("tools/canary.py", "#\n" ** (file_length_lines_max + 1));
    const canary_run = b.addRunArtifact(options.rules);
    canary_run.addDirectoryArg(tree.getDirectory());
    canary_run.expectExitCode(1);
    for (canary_rules) |rule| {
        canary_run.addCheck(.{ .expect_stdout_match = b.fmt("[{s}]", .{rule}) });
    }
    canary_run.addCheck(.{ .expect_stdout_match = "canary.py:501:1: error: [file-length]" });
    canary_run.addCheck(.{ .expect_stdout_match = "canary_program.zig:1:16: error: [relative-import]" });
    canary_run.step.dependOn(&tree_run.step);

    const lint_step = b.step("lint", "Score cognitive complexity, then run the rules of tools/lint.zig");
    lint_step.dependOn(&canary_run.step);
    return lint_step;
}
