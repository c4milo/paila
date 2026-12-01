//! The commit-message linter of CLAUDE.md (Commits): pepegrillo's linter under paila's
//! configuration.
//!
//! Run: `zig build lint-commits`, which checks `origin/main..HEAD`. `.githooks/pre-push` runs the
//! installed binary on each push.
const std = @import("std");
const pepegrillo = @import("pepegrillo");

/// The scopes CLAUDE.md names: each module of docs/design.md §4, then the directories beside
/// them.
pub const module_scopes = [_][]const u8{
    "histogram", "plan", "arguments", "urls", "verdict", "report", "worker", "paila", "tools",
};

/// First words that describe the commit when they must command it.
const third_person_forms = [_][]const u8{
    "adds",    "fixes", "updates", "removes", "implements", "splits",
    "renames", "moves", "makes",   "drops",   "lands",      "keeps",
};

/// Commands whose spelling ends in `ed` or `ing`. The linter reads the end of a word and not its
/// grammar, so without this list it refuses `seed the property`.
const imperative_exceptions = [_][]const u8{
    "bring",  "embed", "seed", "speed", "feed", "exceed", "proceed", "succeed", "shed", "ring",
    "string",
};

/// The keys a trailer may have. `Co-Authored-By` is not one of them: a commit names no AI tool
/// (CLAUDE.md, Commits).
const trailer_keys = [_][]const u8{ "Signed-off-by", "Reviewed-by", "Refs", "Closes" };

pub const config: pepegrillo.commit.Config = .{
    .scope_admits_digits = false,
    .known_scopes = &module_scopes,
    .unknown_scope_reason = "is not a module of the graph",
    .third_person_forms = &third_person_forms,
    .imperative_exceptions = &imperative_exceptions,
    .trailer_keys = &trailer_keys,
};

pub fn main(init: std.process.Init) !void {
    return pepegrillo.commit.main(init, config);
}

const testing = std.testing;
const commit = pepegrillo.commit;

/// Lints `text` under paila's configuration and returns how many findings are errors.
fn error_count(text: []const u8) !usize {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var findings: commit.Findings = .{ .arena = arena, .findings_max = config.findings_max };
    try commit.lint_message_text(arena, config, &findings, "message", text);
    var errors: usize = 0;
    for (findings.items.items) |finding| {
        if (finding.severity == .@"error") errors += 1;
    }
    return errors;
}

test "a commit in the form CLAUDE.md asks for passes" {
    try testing.expectEqual(0, try error_count("feat(histogram): add the merge\n\nThe report adds each worker's counts.\n"));
    try testing.expectEqual(0, try error_count("docs: record the rulings\n"));
}

test "a subject that describes, a final period and a long subject are refused" {
    try testing.expect(try error_count("feat(plan): adds the queue\n") > 0);
    try testing.expect(try error_count("feat(plan): add the queue.\n") > 0);
    try testing.expect(try error_count("feat(plan): " ++ "add the queue " ** 6 ++ "\n") > 0);
}

test "the configuration keeps colibri's limits on a body" {
    try testing.expectEqual(4, config.body_paragraphs_max);
    try testing.expectEqual(150, config.body_words_max);
    try testing.expectEqual(72, config.subject_columns_max);
    for (trailer_keys) |key| try testing.expect(!std.mem.eql(u8, key, "Co-Authored-By"));
}
