//! What the program writes to a terminal (decisions 29 and 32). It asks once, at its start,
//! whether stdout and stderr are terminals, and reads `NO_COLOR` and `TERM`. The report module
//! then writes the form that the program chose, and asks nothing itself.
const std = @import("std");
const arguments = @import("arguments");

/// The progress a run prints on stderr: one line redrawn in place, one line a second, or none.
pub const Shown = enum { none, live, lines };

pub const Forms = struct {
    /// The text report goes to stdout in color, laid out for a terminal.
    paint_out: bool = false,
    /// The progress of the run, on stderr.
    progress: Shown = .none,
};

/// The forms of this run, from `--color`, `--progress`, the two terminals and the environment.
pub fn forms(io: std.Io, environ: *const std.process.Environ.Map, options: *const arguments.Options) Forms {
    const out_terminal = std.Io.File.stdout().isTty(io) catch false;
    const err_terminal = std.Io.File.stderr().isTty(io) catch false;
    return decide(options, out_terminal, err_terminal, .{
        // https://no-color.org: present and not empty.
        .no_color = if (environ.get("NO_COLOR")) |value| value.len > 0 else false,
        .dumb = if (environ.get("TERM")) |value| std.mem.eql(u8, value, "dumb") else false,
    });
}

/// What the environment says of color: `NO_COLOR`, and a terminal that reads no escape code.
pub const Environment = struct { no_color: bool, dumb: bool };

/// The forms that the options, the two terminals and the environment give. `--color always`
/// and `never` decide alone. `auto` colors a terminal that reads escape codes, unless `NO_COLOR`
/// asks for none.
pub fn decide(options: *const arguments.Options, out_terminal: bool, err_terminal: bool, environment: Environment) Forms {
    const allowed = !environment.no_color and !environment.dumb;
    const paint_err = switch (options.color) {
        .always => true,
        .never => false,
        .auto => err_terminal and allowed,
    };
    return .{
        .paint_out = switch (options.color) {
            .always => true,
            .never => false,
            .auto => out_terminal and allowed,
        },
        .progress = shown(options.progress, err_terminal, err_terminal and paint_err and !environment.dumb),
    };
}

/// The progress a run prints (decision 32). With no `--progress`, a terminal on stderr shows the
/// live line and a pipe or a file shows none, so a script reads what it read before. The live
/// line needs a terminal in color, and one line a second takes its place where it cannot run.
fn shown(asked: ?arguments.Progress, err_terminal: bool, live_runs: bool) Shown {
    const wanted = asked orelse if (err_terminal) arguments.Progress.live else .none;
    return switch (wanted) {
        .none => .none,
        .lines => .lines,
        .live => if (live_runs) .live else .lines,
    };
}

const testing = std.testing;

test "decision 29: auto colors a terminal, unless NO_COLOR or a dumb terminal says no" {
    const plain: Environment = .{ .no_color = false, .dumb = false };
    var options: arguments.Options = .{ .progress = .live };
    try testing.expectEqual(Forms{ .paint_out = true, .progress = .live }, decide(&options, true, true, plain));
    try testing.expectEqual(Forms{ .paint_out = false, .progress = .live }, decide(&options, false, true, plain));
    try testing.expectEqual(Forms{ .paint_out = true, .progress = .lines }, decide(&options, true, false, plain));
    try testing.expectEqual(Forms{ .progress = .lines }, decide(&options, true, true, .{ .no_color = true, .dumb = false }));
    try testing.expectEqual(Forms{ .progress = .lines }, decide(&options, true, true, .{ .no_color = false, .dumb = true }));
}

test "decision 29: always and never decide alone, and --progress lines keeps one line a second" {
    const plain: Environment = .{ .no_color = false, .dumb = false };
    var options: arguments.Options = .{ .progress = .live, .color = .always };
    try testing.expectEqual(Forms{ .paint_out = true, .progress = .lines }, decide(&options, false, false, .{ .no_color = true, .dumb = false }));
    try testing.expectEqual(Forms{ .paint_out = true, .progress = .live }, decide(&options, false, true, .{ .no_color = true, .dumb = false }));
    options.color = .never;
    try testing.expectEqual(Forms{ .progress = .lines }, decide(&options, true, true, plain));
    options = .{ .progress = .lines };
    try testing.expectEqual(Forms{ .paint_out = true, .progress = .lines }, decide(&options, true, true, plain));
}

test "decision 32: with no --progress, a terminal shows the live line, and a pipe shows none" {
    const plain: Environment = .{ .no_color = false, .dumb = false };
    var options: arguments.Options = .{};
    try testing.expectEqual(Forms{ .paint_out = true, .progress = .live }, decide(&options, true, true, plain));
    try testing.expectEqual(Forms{ .paint_out = true, .progress = .none }, decide(&options, true, false, plain));
    // A terminal that takes no live line still shows one line a second.
    try testing.expectEqual(Forms{ .progress = .lines }, decide(&options, true, true, .{ .no_color = true, .dumb = false }));
    try testing.expectEqual(Forms{ .progress = .lines }, decide(&options, true, true, .{ .no_color = false, .dumb = true }));
    options.progress = .none;
    try testing.expectEqual(Forms{ .paint_out = true, .progress = .none }, decide(&options, true, true, plain));
}
