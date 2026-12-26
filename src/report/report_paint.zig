//! The escape codes of the text in a terminal (decision 29): 256 colors and bold, which the
//! report writes itself. Each call writes through the caller's writer and allocates nothing.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const format = @import("report_format.zig");

const Writer = std.Io.Writer;
const Color = constants.Color;

const escape = "\x1b[";
/// Ends each color and bold.
pub const reset = escape ++ "0m";
/// Starts bold, in the color that is on.
pub const bold_on = escape ++ "1m";
/// Moves to the start of the line and erases it, so the live line draws over itself.
pub const erase_line = "\r" ++ escape ++ "2K";

pub fn color(writer: *Writer, chosen: Color) Writer.Error!void {
    try writer.print(escape ++ "38;5;{d}m", .{@intFromEnum(chosen)});
}

/// `text` in `chosen`, and the color ended after it.
pub fn painted(writer: *Writer, chosen: Color, text: []const u8) Writer.Error!void {
    try color(writer, chosen);
    try writer.writeAll(text);
    try writer.writeAll(reset);
}

/// `text` in bold, in `chosen`.
pub fn bold(writer: *Writer, chosen: Color, text: []const u8) Writer.Error!void {
    try writer.print(escape ++ "1;38;5;{d}m", .{@intFromEnum(chosen)});
    try writer.writeAll(text);
    try writer.writeAll(reset);
}

/// `text` in bold `ink` on `background`, with a space on each side.
pub fn badge(writer: *Writer, background: Color, ink: Color, text: []const u8) Writer.Error!void {
    try writer.print(escape ++ "1;38;5;{d};48;5;{d}m ", .{ @intFromEnum(ink), @intFromEnum(background) });
    try writer.writeAll(text);
    try writer.writeAll(" " ++ reset);
}

/// A label of the left column: two spaces, the label dim, and spaces to `label_columns`.
pub fn label(writer: *Writer, text: []const u8) Writer.Error!void {
    try writer.writeAll("  ");
    try painted(writer, .dim, text);
    try spaces(writer, constants.label_columns -| columns(text));
}

/// The columns that `text` takes in a terminal: a UTF-8 continuation byte adds none.
pub fn columns(text: []const u8) u32 {
    var count: u32 = 0;
    for (text) |byte| {
        if (byte & continuation_mask != continuation_bits) count += 1;
    }
    return count;
}

/// The top two bits of a UTF-8 continuation byte, and their value.
const continuation_mask: u8 = 0b1100_0000;
const continuation_bits: u8 = 0b1000_0000;

pub fn spaces(writer: *Writer, count: u32) Writer.Error!void {
    try writer.splatByteAll(' ', count);
}

/// `glyph` `count` times in `chosen`, or nothing for none.
pub fn run(writer: *Writer, chosen: Color, glyph: []const u8, count: u64) Writer.Error!void {
    if (count == 0) return;
    try color(writer, chosen);
    for (0..count) |_| try writer.writeAll(glyph);
    try writer.writeAll(reset);
}

/// A share's bar: one cell for each `per_mille_per_cell` of `per_mille`, rounded, up to
/// `bar_cells`, and a mark after the cells that `limit_per_mille` fills.
pub fn bar(writer: *Writer, per_mille: u64, limit_per_mille: u64, filled: Color) Writer.Error!void {
    const cells = @min(constants.bar_cells, (per_mille + constants.per_mille_per_half_cell) / constants.per_mille_per_cell);
    const mark = limit_per_mille / constants.per_mille_per_cell;
    assert(mark > 0 and mark < constants.bar_cells);
    try run(writer, filled, "█", @min(cells, mark));
    try run(writer, .faint, "░", mark -| cells);
    try painted(writer, .dim, "│");
    try run(writer, filled, "█", cells -| mark);
    try run(writer, .faint, "░", constants.bar_cells - @max(cells, mark));
}

/// The text that `write` writes to a buffer of its own, for a call that pads it.
pub fn text_of(buffer: *[constants.number_bytes_max]u8, comptime write: anytype, value: u64) []const u8 {
    var writer: Writer = .fixed(buffer);
    write(&writer, value) catch unreachable;
    return writer.buffered();
}

/// A count with commas, then its word.
pub fn counted(writer: *Writer, value: u64, word: []const u8) Writer.Error!void {
    try format.count(writer, value);
    try writer.writeAll(word);
}

const testing = std.testing;

test "decision 29: a column is a character, whatever its bytes" {
    try testing.expectEqual(6, columns("101 µs"));
    try testing.expectEqual(1, columns("█"));
    try testing.expectEqual(0, columns(""));
}

test "decision 29: a bar fills a cell for each 1%, marks its limit, and stops at 20%" {
    var buffer: [512]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try bar(&writer, 11, 100, .red);
    const empty = escape ++ "38;5;240m";
    const filled = escape ++ "38;5;203m";
    try testing.expectEqualStrings(filled ++ "█" ++ reset ++ empty ++ "░" ** 9 ++ reset ++ escape ++ "38;5;245m│" ++ reset ++ empty ++ "░" ** 10 ++ reset, writer.buffered());
    writer = .fixed(&buffer);
    try bar(&writer, 1_000, 100, .red);
    try testing.expectEqual(20, std.mem.count(u8, writer.buffered(), "█"));
    // 1.5% rounds to two cells.
    writer = .fixed(&buffer);
    try bar(&writer, 15, 100, .red);
    try testing.expectEqual(2, std.mem.count(u8, writer.buffered(), "█"));
    writer = .fixed(&buffer);
    try bar(&writer, 4, 100, .red);
    try testing.expectEqual(0, std.mem.count(u8, writer.buffered(), "█"));
    try testing.expectEqual(20, std.mem.count(u8, writer.buffered(), "░"));
}
