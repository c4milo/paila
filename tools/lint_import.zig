//! relative-import as paila holds it (the owner's ruling of 2026-12-02). A file of a module's
//! folder imports no file outside its folder, which is pepegrillo's rule. The program's module has
//! its root at `src/main.zig` and its files beside it, so the build would let one of them import a
//! file of another module by its path. A file directly in `src/` therefore imports a module by
//! name, or a file beside it by its bare name, and no path that holds a `/`.
const std = @import("std");
const pepegrillo = @import("pepegrillo");
const lint = pepegrillo.lint;

const Ast = std.zig.Ast;

/// The folder whose own Zig files are the program's.
const program_folder = "src";

/// The rule: `Folder`, pepegrillo's relative-import, for each file of a module's folder, and the
/// check of a bare name for each file of the program.
pub fn Rule(comptime Folder: type) type {
    return struct {
        pub const name = Folder.name;

        pub fn check(context: *lint.report.Context, file: *const lint.report.File) !void {
            if (!is_program_file(file.path)) return Folder.check(context, file);
            const tree = file.tree orelse return;
            var walker: Walker = .{ .tree = tree, .findings = &context.findings, .path = file.path, .rule = name };
            for (tree.rootDecls()) |declaration| walker.child(declaration);
            if (walker.failure) |failure| return failure;
        }
    };
}

/// Whether `path` is a Zig file of the program: its folder is `src` itself.
fn is_program_file(path: []const u8) bool {
    return std.mem.endsWith(u8, path, lint.paths.zig_extension) and std.mem.eql(u8, lint.paths.parent_basename(path), program_folder);
}

/// The walk over each node of one file of the program.
const Walker = struct {
    tree: *const Ast,
    findings: *lint.report.Findings,
    path: []const u8,
    rule: []const u8,
    depth: u32 = 0,
    /// The first error a visit returned, which `check` returns once the walk ends.
    failure: ?anyerror = null,

    pub fn child(walker: *Walker, node: Ast.Node.Index) void {
        walker.depth += 1;
        defer walker.depth -= 1;
        std.debug.assert(walker.depth <= lint.ast.tree_depth_max);
        walker.visit(node) catch |failure| {
            walker.failure = failure;
        };
    }

    fn visit(walker: *Walker, node: Ast.Node.Index) !void {
        if (lint.ast.imported_path(walker.tree, node)) |imported| {
            if (std.mem.indexOfScalar(u8, imported, '/') != null) {
                const location = lint.ast.node_location(walker.tree, node);
                try walker.findings.add(walker.path, location.line, location.column, walker.rule, message, .{ .path = imported });
            }
        }
        lint.ast.for_each_child_reading(walker.tree, node, .every_prototype, walker);
    }
};

const message = "@import(\"{[path]s}\") reaches into another folder from the program; import the module by name";

const testing = std.testing;

/// The module folders' half, as tools/lint.zig configures it.
const Folders = lint.rules.relative_import.Rule(.{
    .scope = .{ .extensions = &.{lint.paths.zig_extension}, .include_directories = &.{"src"} },
    .mode = .leaves_subsystem,
});

test "the owner's ruling of 2026-12-02: the program imports a module by name, or a file beside it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const rule = Rule(Folders);
    const beside: [:0]const u8 = "const run = @import(\"run.zig\");\nconst worker = @import(\"worker\");\n";
    try testing.expectEqual(0, (try lint.harness.run(arena, rule, "src/main.zig", beside)).len);
    const reaching: [:0]const u8 = "const worker = @import(\"worker/worker.zig\");\n";
    try testing.expectEqual(1, (try lint.harness.run(arena, rule, "src/main.zig", reaching)).len);
    // A file of a module's folder keeps pepegrillo's rule: a file of its folder, and no other.
    const sibling: [:0]const u8 = "const constants = @import(\"constants.zig\");\n";
    try testing.expectEqual(0, (try lint.harness.run(arena, rule, "src/worker/worker.zig", sibling)).len);
    const leaving: [:0]const u8 = "const plan = @import(\"../plan/plan.zig\");\n";
    try testing.expectEqual(1, (try lint.harness.run(arena, rule, "src/worker/worker.zig", leaving)).len);
}
