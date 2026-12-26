//! paila's build: the module graph (build/modules.zig) and the checks.
//!
//! - `zig build` builds what exists. `-Drelease` builds ReleaseSafe. ReleaseFast and ReleaseSmall
//!   are not offered, because assertions stay on.
//! - `zig build test` runs the lint, the format check, the hook check, each module's tests, the
//!   tools' own tests and the check of each protocol. `zig build test-<module>` runs one module's
//!   tests alone.
//! - `zig build lint-commits` checks the commit messages of `origin/main..HEAD`, and
//!   `zig build hooks` points this clone's core.hooksPath at .githooks. Before a push,
//!   the hook also runs `zig build pre-push`: the format check and the lint.
//!
//! The tools take pepegrillo, a lazy package in build.zig.zon, which the program never links.
const std = @import("std");
const assert = std.debug.assert;
const modules = @import("build/modules.zig");
const lint = @import("build/lint.zig");

/// Every directory `zig build lint` scores and `zig build fmt` checks, beside build.zig itself.
const source_directories = [_][]const u8{ "build", "src", "tools" };

/// Every directory and file the rules of tools/lint.zig read.
const lint_rule_directories = [_][]const u8{ "build", "src", "tools", "docs" };
const lint_rule_files = [_][]const u8{ "README.md", "CLAUDE.md" };

/// Every tool whose own tests `zig build test` runs.
const tool_test_roots = [_][]const u8{ "tools/lint.zig", "tools/commit_lint.zig", "tools/stall_server_arrivals.zig" };

/// The most steps of `zig build test` beside the protocol checks: the lint, each module's tests,
/// each tool's tests, the hook check, the charts' test, the arrivals' test and the format check.
const others_max = 16;

/// The git revision range `zig build lint-commits` checks.
const commit_lint_range = "origin/main..HEAD";

/// The directory `zig build hooks` points this clone's core.hooksPath at, and its pre-push hook:
/// a copy of pepegrillo's, which `zig build test` compares byte for byte.
const hooks_directory = ".githooks";
const pre_push_hook = hooks_directory ++ "/pre-push";

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });
    assert(optimize == .Debug or optimize == .ReleaseSafe);

    const graph = modules.add(b, target, optimize);

    const paila = b.addExecutable(.{ .name = "paila", .root_module = graph.module("paila") });
    b.installArtifact(paila);

    const pepegrillo_dependency = b.lazyDependency("pepegrillo", .{}) orelse return;
    const pepegrillo = pepegrillo_dependency.module("pepegrillo");

    // Each step of `test` but the protocol checks, which run after them.
    var others: [others_max]*std.Build.Step = undefined;
    var others_count: usize = 0;

    const test_step = b.step("test", "Run the lint, the format check and every test");
    const lint_step = lint.add(b, .{
        .source_directories = &source_directories,
        .rule_directories = &lint_rule_directories,
        .rule_files = &lint_rule_files,
        .complexity = b.addExecutable(.{
            .name = "cognitive_complexity",
            .root_module = tool_module(b, pepegrillo, "tools/cognitive_complexity.zig"),
        }),
        .rules = b.addExecutable(.{
            .name = "lint",
            .root_module = tool_module(b, pepegrillo, "tools/lint.zig"),
        }),
    });
    others[others_count] = lint_step;
    others_count += 1;

    for (graph.slice()) |entry| {
        const run = &b.addRunArtifact(b.addTest(.{ .name = entry.name, .root_module = entry.module })).step;
        others[others_count] = run;
        others_count += 1;
        narrow_test_step(b, entry.name).dependOn(run);
    }

    const tool_test_step = narrow_test_step(b, "tools");
    for (tool_test_roots) |root| {
        const run = &b.addRunArtifact(b.addTest(.{
            .name = std.fs.path.stem(root),
            .root_module = tool_module(b, pepegrillo, root),
        })).step;
        others[others_count] = run;
        others_count += 1;
        tool_test_step.dependOn(run);
    }

    others[others_count] = add_hook_check_step(b, pepegrillo_dependency);
    others_count += 1;
    others[others_count] = add_charts_check_step(b);
    others_count += 1;
    others[others_count] = add_arrivals_check_step(b);
    others_count += 1;
    add_commit_lint_step(b, pepegrillo);
    add_hooks_step(b);

    const fmt_step = b.step("fmt", "Check the format of every Zig source");
    fmt_step.dependOn(&b.addFmt(.{ .paths = &(.{"build.zig"} ++ source_directories), .check = true }).step);
    others[others_count] = fmt_step;
    others_count += 1;
    const pre_push_step = b.step("pre-push", "Run the quick checks that .githooks/pre-push runs");
    pre_push_step.dependOn(fmt_step);
    pre_push_step.dependOn(lint_step);

    for (others[0..others_count]) |other| test_step.dependOn(other);
    add_check_steps(b, test_step, others[0..others_count], target, optimize, paila);
}

/// `zig build test-charts`: bench/compare/chart.py's own test, which draws each chart of a
/// comparison from synthetic records and holds its version line.
fn add_charts_check_step(b: *std.Build) *std.Build.Step {
    const run = b.addSystemCommand(&.{ "python3", "bench/compare/chart.py", "--test" });
    run.setEnvironmentVariable("PYTHONDONTWRITEBYTECODE", "1");
    run.has_side_effects = true;
    narrow_test_step(b, "charts").dependOn(&run.step);
    return &run.step;
}

/// `zig build test-arrivals`: bench/compare/arrivals.py's own test, which reads servers' files of
/// arrivals that it writes, and holds the lateness and the report's rows to known answers.
fn add_arrivals_check_step(b: *std.Build) *std.Build.Step {
    const run = b.addSystemCommand(&.{ "python3", "bench/compare/arrivals.py", "--test" });
    run.setEnvironmentVariable("PYTHONDONTWRITEBYTECODE", "1");
    run.has_side_effects = true;
    narrow_test_step(b, "arrivals").dependOn(&run.step);
    return &run.step;
}

/// `zig build test-<name>`: the tests of one module, or of the tools, with nothing else in the
/// graph. A mutation is measured against the narrowest step that can catch it.
fn narrow_test_step(b: *std.Build, name: []const u8) *std.Build.Step {
    return b.step(b.fmt("test-{s}", .{name}), b.fmt("Run the {s} tests alone", .{name}));
}

/// A host module that imports `pepegrillo`, compiled in Debug: each tool, and nothing else.
fn tool_module(b: *std.Build, pepegrillo: *std.Build.Module, root_source_file: []const u8) *std.Build.Module {
    const module = b.createModule(.{
        .root_source_file = b.path(root_source_file),
        .target = b.graph.host,
        .optimize = .Debug,
    });
    module.addImport("pepegrillo", pepegrillo);
    return module;
}

/// The protocols `tools/run_check.sh` runs the program over, each in a step `<protocol>-check`.
const check_protocols = [_][]const u8{ "h11", "h2", "h11-tls", "h2-tls", "h3" };

/// `zig build h11-check`, `h2-check`, `h11-tls-check`, `h2-tls-check` and `h3-check`:
/// tools/run_check.sh runs
/// the program over one protocol against `stall_server`, a test-only server on colibri's own
/// loop, and holds each run's JSON to check 2 and INV-1 of docs/design.md §14. The server takes
/// colibri with `.rotor = true`, which the program does not. `zig build stall-server` installs it.
///
/// Check 2 holds a run to times, which other work on the cores moves. So the checks run one after
/// another, and under `zig build test` they run after each step of `others`.
fn add_check_steps(
    b: *std.Build,
    test_step: *std.Build.Step,
    others: []const *std.Build.Step,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    paila: *std.Build.Step.Compile,
) void {
    const release = optimize == .ReleaseSafe;
    const module = b.createModule(.{
        .root_source_file = b.path("tools/stall_server.zig"),
        .target = target,
        .optimize = optimize,
    });
    module.addImport("colibri", b.dependency("colibri", .{ .target = target, .release = release, .rotor = true }).module("colibri"));
    module.addImport("stdx", b.dependency("stdx", .{ .target = target, .release = release, .crypto = true }).module("stdx"));
    const stall_server = b.addExecutable(.{ .name = "stall_server", .root_module = module });
    b.step("stall-server", "Install the test-only server").dependOn(&b.addInstallArtifact(stall_server, .{}).step);
    var previous: ?*std.Build.Step = null;
    var previous_in_test: ?*std.Build.Step = null;
    for (check_protocols) |protocol| {
        const run = add_check_run(b, paila, stall_server, protocol, previous);
        previous = run;
        b.step(b.fmt("{s}-check", .{protocol}), b.fmt("Run the program over {s} against a server that stalls (check 2)", .{protocol})).dependOn(run);
        // The same run for `zig build test`, after each other step of it.
        const in_test = add_check_run(b, paila, stall_server, protocol, previous_in_test);
        for (others) |other| in_test.dependOn(other);
        previous_in_test = in_test;
    }
    test_step.dependOn(previous_in_test.?);
}

/// One run of tools/run_check.sh over `protocol`, after `previous` when there is one.
fn add_check_run(
    b: *std.Build,
    paila: *std.Build.Step.Compile,
    stall_server: *std.Build.Step.Compile,
    protocol: []const u8,
    previous: ?*std.Build.Step,
) *std.Build.Step {
    const run = b.addSystemCommand(&.{ "bash", "tools/run_check.sh" });
    run.addArtifactArg(paila);
    run.addArtifactArg(stall_server);
    run.addArg(protocol);
    run.setCwd(b.path("."));
    // The script names NO_COLOR for each run it makes (decision 29), so the build leaves it be.
    run.color = .manual;
    if (previous) |step| run.step.dependOn(step);
    return &run.step;
}

/// `zig build hook-check`: .githooks/pre-push must equal the hook of the pinned pepegrillo.
/// After a pepegrillo bump, copy the new hook over it.
fn add_hook_check_step(b: *std.Build, pepegrillo: *std.Build.Dependency) *std.Build.Step {
    const compare = b.addSystemCommand(&.{"cmp"});
    compare.addFileArg(pepegrillo.path("hooks/pre-push"));
    compare.addFileArg(b.path(pre_push_hook));
    const step = b.step("hook-check", "Require " ++ pre_push_hook ++ " to equal pepegrillo's hook");
    step.dependOn(&compare.step);
    return step;
}

/// `zig build lint-commits`: the commit rules of CLAUDE.md over the commits this branch adds.
/// `zig build install-commit-lint` installs the linter alone, which .githooks/pre-push runs.
fn add_commit_lint_step(b: *std.Build, pepegrillo: *std.Build.Module) void {
    const tool = b.addExecutable(.{
        .name = "commit_lint",
        .root_module = tool_module(b, pepegrillo, "tools/commit_lint.zig"),
    });
    const install_tool = b.addInstallArtifact(tool, .{});
    b.getInstallStep().dependOn(&install_tool.step);
    b.step("install-commit-lint", "Install the commit-message linter alone").dependOn(&install_tool.step);
    const run = b.addRunArtifact(tool);
    run.addArgs(&.{ "--range", commit_lint_range });
    b.step("lint-commits", "Check the commit messages this branch adds").dependOn(&run.step);
}

fn add_hooks_step(b: *std.Build) void {
    const run = b.addSystemCommand(&.{ "git", "config", "core.hooksPath", hooks_directory });
    b.step("hooks", "Point this clone's core.hooksPath at " ++ hooks_directory).dependOn(&run.step);
}
