//! What the program writes to a terminal (decision 29). It asks once, at its start, whether
//! stdout and stderr are terminals, and reads `NO_COLOR` and `TERM`. The report module then
//! writes the form that the program chose, and asks nothing itself.
const std = @import("std");
const arguments = @import("arguments");

pub const Forms = struct {
    /// The text report goes to stdout in color, laid out for a terminal.
    paint_out: bool = false,
    /// `--progress` redraws one line in place on stderr, in color.
    live: bool = false,
};

/// The forms of this run, from `--color`, the two terminals and the environment.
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
/// asks for none. The live line needs a terminal in color, and no `--no-tui`.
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
        .live = options.progress and !options.no_tui and err_terminal and paint_err and !environment.dumb,
    };
}

const testing = std.testing;

test "decision 29: auto colors a terminal, unless NO_COLOR or a dumb terminal says no" {
    const plain: Environment = .{ .no_color = false, .dumb = false };
    var options: arguments.Options = .{ .progress = true };
    try testing.expectEqual(Forms{ .paint_out = true, .live = true }, decide(&options, true, true, plain));
    try testing.expectEqual(Forms{ .paint_out = false, .live = true }, decide(&options, false, true, plain));
    try testing.expectEqual(Forms{ .paint_out = true, .live = false }, decide(&options, true, false, plain));
    try testing.expectEqual(Forms{}, decide(&options, true, true, .{ .no_color = true, .dumb = false }));
    try testing.expectEqual(Forms{}, decide(&options, true, true, .{ .no_color = false, .dumb = true }));
}

test "decision 29: always and never decide alone, and --no-tui keeps one line a second" {
    const plain: Environment = .{ .no_color = false, .dumb = false };
    var options: arguments.Options = .{ .progress = true, .color = .always };
    try testing.expectEqual(Forms{ .paint_out = true, .live = false }, decide(&options, false, false, .{ .no_color = true, .dumb = false }));
    try testing.expectEqual(Forms{ .paint_out = true, .live = true }, decide(&options, false, true, .{ .no_color = true, .dumb = false }));
    options.color = .never;
    try testing.expectEqual(Forms{}, decide(&options, true, true, plain));
    options = .{ .progress = true, .no_tui = true };
    try testing.expectEqual(Forms{ .paint_out = true, .live = false }, decide(&options, true, true, plain));
    options = .{};
    try testing.expectEqual(Forms{ .paint_out = true, .live = false }, decide(&options, true, true, plain));
}
