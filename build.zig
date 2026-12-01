//! paila's build: the module graph (build/modules.zig) and the checks.
//!
//! - `zig build` builds what exists. `-Drelease` builds ReleaseSafe. ReleaseFast and ReleaseSmall
//!   are not offered, because assertions stay on.
//! - `zig build test` runs the lint, the format check, the hook check, each module's tests and
//!   the tools' own tests. `zig build test-<module>` runs one module's tests alone.
//! - `zig build lint-commits` checks the commit messages of `origin/main..HEAD`, and
//!   `zig build hooks` points this clone's core.hooksPath at .githooks.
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
const tool_test_roots = [_][]const u8{ "tools/lint.zig", "tools/commit_lint.zig" };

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

    const pepegrillo_dependency = b.lazyDependency("pepegrillo", .{}) orelse return;
    const pepegrillo = pepegrillo_dependency.module("pepegrillo");

    const test_step = b.step("test", "Run the lint, the format check and every test");
    test_step.dependOn(lint.add(b, .{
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
    }));

    for (graph.slice()) |entry| {
        const run = &b.addRunArtifact(b.addTest(.{ .name = entry.name, .root_module = entry.module })).step;
        test_step.dependOn(run);
        narrow_test_step(b, entry.name).dependOn(run);
    }

    const tool_test_step = narrow_test_step(b, "tools");
    for (tool_test_roots) |root| {
        const run = &b.addRunArtifact(b.addTest(.{
            .name = std.fs.path.stem(root),
            .root_module = tool_module(b, pepegrillo, root),
        })).step;
        test_step.dependOn(run);
        tool_test_step.dependOn(run);
    }

    test_step.dependOn(add_hook_check_step(b, pepegrillo_dependency));
    add_commit_lint_step(b, pepegrillo);
    add_hooks_step(b);

    const fmt_step = b.step("fmt", "Check the format of every Zig source");
    fmt_step.dependOn(&b.addFmt(.{ .paths = &(.{"build.zig"} ++ source_directories), .check = true }).step);
    test_step.dependOn(fmt_step);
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
