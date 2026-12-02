//! The module graph of docs/design.md §4: one module for each directory of `src/`, with its
//! imports listed. A module can `@import` only what this file gives it, so the build holds the
//! direction of each dependency, and no review has to.
//!
//! Each module's root is the file named after its directory, as `src/histogram/histogram.zig`.
//! The program's module, `paila`, is the one exception: its root is `src/main.zig`, and its files
//! sit beside it in `src/` (the owner's ruling of 2026-12-02). A step adds its module here in the
//! commit that first holds it.
const std = @import("std");

/// One module whose tests `zig build test` and `zig build test-<name>` run.
pub const Entry = struct {
    name: []const u8,
    module: *std.Build.Module,
};

/// The most modules the graph holds: the eight of docs/design.md §4, and the modules of the four
/// packages that `worker` and `paila` import.
const entries_max = 8;
const packages_max = 5;

pub const Graph = struct {
    entries: [entries_max]Entry = undefined,
    count: usize = 0,
    /// The modules of the packages in build.zig.zon, which a module of `src/` may import by name.
    packages: [packages_max]Entry = undefined,
    packages_count: usize = 0,

    /// Each module of `src/` made so far, in dependency order.
    pub fn slice(graph: *const Graph) []const Entry {
        return graph.entries[0..graph.count];
    }

    /// The module named `name`, which a later module imports.
    pub fn module(graph: *const Graph, name: []const u8) *std.Build.Module {
        for (graph.slice()) |entry| {
            if (std.mem.eql(u8, entry.name, name)) return entry.module;
        }
        for (graph.packages[0..graph.packages_count]) |entry| {
            if (std.mem.eql(u8, entry.name, name)) return entry.module;
        }
        std.debug.panic("build/modules.zig: no module named {s}", .{name});
    }

    fn add_package(graph: *Graph, name: []const u8, made: *std.Build.Module) void {
        graph.packages[graph.packages_count] = .{ .name = name, .module = made };
        graph.packages_count += 1;
    }

    fn add_module(
        graph: *Graph,
        b: *std.Build,
        target: std.Build.ResolvedTarget,
        optimize: std.builtin.OptimizeMode,
        name: []const u8,
        imports: []const []const u8,
    ) void {
        // The program's root is src/main.zig, and each other module's is its folder's file.
        const root = if (std.mem.eql(u8, name, program)) "src/main.zig" else b.fmt("src/{s}/{s}.zig", .{ name, name });
        const made = b.createModule(.{
            .root_source_file = b.path(root),
            .target = target,
            .optimize = optimize,
        });
        for (imports) |import| made.addImport(import, graph.module(import));
        graph.entries[graph.count] = .{ .name = name, .module = made };
        graph.count += 1;
    }
};

/// The module of the program, whose files sit in `src/` beside the folders of the others.
const program = "paila";

/// Makes each module of `src/`. A module that imports nothing reads no clock, makes no system
/// call and allocates nothing (docs/design.md §4).
///
/// colibri, stdx and Rotor come by the options that colibri gives them, so the build holds one stdx
/// and one Rotor. paila passes colibri no `.rotor = true`: its clients are `.hosted`, on the
/// worker's own loop.
pub fn add(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) Graph {
    const release = optimize == .ReleaseSafe;
    var graph: Graph = .{};
    graph.add_package("colibri", b.dependency("colibri", .{ .target = target, .release = release }).module("colibri"));
    graph.add_package("stdx", b.dependency("stdx", .{ .target = target, .release = release, .crypto = true }).module("stdx"));
    const rotor = b.dependency("rotor", .{ .target = target, .release = release }).module("rotor");
    graph.add_package("rotor", rotor);
    // cocuyo's engine runs on the program's Rotor, which the build binds into it.
    const cocuyo = b.dependency("cocuyo", .{ .target = target, .release = release });
    const cocuyo_rotor = cocuyo.module("cocuyo_rotor");
    cocuyo_rotor.addImport("rotor", rotor);
    graph.add_package("cocuyo", cocuyo.module("cocuyo"));
    graph.add_package("cocuyo_rotor", cocuyo_rotor);
    graph.add_module(b, target, optimize, "histogram", &.{});
    graph.add_module(b, target, optimize, "plan", &.{});
    graph.add_module(b, target, optimize, "arguments", &.{});
    graph.add_module(b, target, optimize, "urls", &.{});
    graph.add_module(b, target, optimize, "verdict", &.{});
    graph.add_module(b, target, optimize, "report", &.{ "histogram", "verdict" });
    graph.add_module(b, target, optimize, "worker", &.{ "histogram", "plan", "colibri", "rotor", "stdx" });
    graph.add_module(b, target, optimize, program, &.{ "arguments", "urls", "plan", "verdict", "report", "worker", "stdx", "rotor", "cocuyo", "cocuyo_rotor" });
    return graph;
}
