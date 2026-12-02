//! The help of `--help`, and of no argument (decision 33): in color when stdout is a terminal
//! that takes it, as the report is (decision 29), and as plain text elsewhere.
const std = @import("std");
const arguments = @import("arguments");
const report = @import("report");
const constants = @import("constants.zig");
const terminal = @import("terminal.zig");

pub fn write(io: std.Io, environ: *const std.process.Environ.Map, options: *const arguments.Options, out: *std.Io.Writer) !void {
    const painted = terminal.forms(io, environ, options).paint_out;
    try report.write_help(constants.version, painted, out);
}

const testing = std.testing;

/// The flags that the command line reads: the fields of the type that `arguments.form` names.
const Flag = @typeInfo(@TypeOf(arguments.form)).@"fn".params[0].type.?;

test "decision 33: the help names each flag that the command line reads, by its long name" {
    var buffer: [constants.output_buffer_bytes]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try report.write_help(constants.version, false, &writer);
    inline for (@typeInfo(Flag).@"enum".fields) |field| {
        var name: [field.name.len]u8 = field.name[0..field.name.len].*;
        std.mem.replaceScalar(u8, &name, '_', '-');
        const long = "--" ++ name;
        if (std.mem.indexOf(u8, writer.buffered(), long ++ " ") == null) {
            std.debug.print("the help lacks {s}\n", .{long});
            return error.TestUnexpectedResult;
        }
    }
}

test "decision 33: each flag that the help names is one that the command line reads" {
    var buffer: [constants.output_buffer_bytes]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try report.write_help(constants.version, false, &writer);
    var lines = std.mem.splitScalar(u8, writer.buffered(), '\n');
    var named: u32 = 0;
    while (lines.next()) |line| {
        // A flag's line starts with its name after the indent: `  -r, --rate <rate>`.
        if (!std.mem.startsWith(u8, line, "  -")) continue;
        var words = std.mem.tokenizeAny(u8, line, " ,");
        while (words.next()) |word| {
            if (!std.mem.startsWith(u8, word, "-")) break;
            var refusal: arguments.Refusal = .{};
            if (arguments.parse(&.{word}, &refusal)) |_| {} else |failure| try testing.expect(failure != error.UnknownFlag);
            named += 1;
        }
    }
    try testing.expect(named >= @typeInfo(Flag).@"enum".fields.len);
}
