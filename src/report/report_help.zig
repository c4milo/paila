//! The help that `paila --help`, and `paila` with no argument, print (docs/design.md §10, decision
//! 33). A terminal gets it in color, laid out as Charm's command lines lay out theirs: a badge
//! for each section, each example's command painted word by word, and the flags in columns. A
//! pipe or a file gets the same lines as plain text.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const paint = @import("report_paint.zig");

const Writer = std.Io.Writer;

/// One flag of the help: its short name or "", its long name, the placeholder of its value or
/// "", and the lines of what it does.
const Flag = struct {
    short: []const u8 = "",
    long: []const u8,
    value: []const u8 = "",
    lines: []const []const u8,
};

/// The flags of one part of a run, and the lines of a note under them.
const Group = struct { title: []const u8, flags: []const Flag, note: []const []const u8 = &.{} };

const Example = struct { comment: []const u8, command: []const u8 };

/// The column where a flag's text starts.
const flag_text_column: u32 = 29;
/// The columns before a section's lines.
const indent = "  ";
/// Between a flag's short name and its long one.
const name_separator = ", ";
/// The byte that starts an escape code.
const escape_byte: u8 = '\x1b';

const summary = "an open-loop HTTP load generator on colibri and Rotor";

const about = [_][]const u8{
    "Request i is planned at start + i / rate, and its latency counts from that instant. A",
    "server that stalls shows in the numbers, and the report says which side was the limit.",
};

const usages = [_][]const u8{
    "paila -r <rate> -d <time> -c <connections> [flags] <url>",
    "paila -r <rate> -d <time> -c <connections> [flags] --urls <file>",
    "paila --bursts <n>/<time> -d <time> -c <connections> [flags] <url>",
};

const examples = [_]Example{
    .{ .comment = "2,000 requests a second for 30 s, on 8 connections", .command = "paila -r 2k -d 30s -c 8 http://localhost:8080/" },
    .{ .comment = "h2 over TLS, with 16 streams on each of 32 connections", .command = "paila -r 40k -d 30s -c 32 -s 16 --http-version 2 https://localhost:8443/" },
    .{ .comment = "a rate that grows from 1,000 to 20,000 requests a second", .command = "paila -r 1k --ramp-to 20k -d 60s -c 32 http://localhost:8080/" },
    .{ .comment = "the highest of five rates whose p99 stays under 10 ms, on the same connections", .command = "paila -r 2k,5k,10k,20k,40k -d 10s -c 32 --bound p99=10ms http://localhost:8080/" },
    .{ .comment = "gRPC calls, whose message is the bytes of a file", .command = "paila -r 2k -d 30s -c 8 --grpc --body-file call.bin https://localhost:8443/pkg.Svc/Call" },
    .{ .comment = "the report as JSON, for a script", .command = "paila -r 20k -d 30s -c 16 --format json http://localhost:8080/ | jq .paila.limit" },
};

const groups = [_]Group{
    .{ .title = "THE PLAN", .flags = &.{
        .{ .short = "-r", .long = "--rate", .value = "<rate>", .lines = &.{ "the requests a second, for all workers together; a list", "of rising rates is a ladder, a step each -d: 1k,2k,4k" } },
        .{ .short = "-d", .long = "--duration", .value = "<time>", .lines = &.{"the time of the plan, a day at most"} },
        .{ .long = "--warmup", .value = "<time>", .lines = &.{"time before the plan, whose requests count in no number"} },
        .{ .long = "--bursts", .value = "<n>/<time>", .lines = &.{ "n requests at one instant, each time: 100/250ms;", "no -r beside it" } },
        .{ .long = "--arrivals", .value = "<even|random>", .lines = &.{"even gaps, or gaps drawn at random from --seed"} },
        .{ .long = "--seed", .value = "<n>", .lines = &.{"the seed of --arrivals random, 1 by default"} },
        .{ .long = "--ramp-to", .value = "<rate>", .lines = &.{"the rate at the end: it changes in a line from -r"} },
        .{ .long = "--bound", .value = "<p>=<time>", .lines = &.{ "stop a ladder at the first step whose p50, p90, p99", "or p99.9 passes the time, or that fails: p99=10ms" } },
    } },
    .{ .title = "THE CONNECTIONS", .flags = &.{
        .{ .short = "-c", .long = "--connections", .value = "<n>", .lines = &.{"the connections, 1,024 at most"} },
        .{ .short = "-s", .long = "--streams", .value = "<n>", .lines = &.{ "the requests of each connection at once: the streams", "of h2 or h3, 100 at most, or the depth of an h11", "pipeline, 16 at most" } },
        .{ .short = "-t", .long = "--timeout", .value = "<time>", .lines = &.{"end a request this long after its send: 1ms to 1h"} },
        .{ .long = "--http-version", .value = "<v>", .lines = &.{"1.1, 2 or 3: h11 by default, and h2 with --grpc"} },
    } },
    .{ .title = "THE REQUESTS", .flags = &.{
        .{ .long = "--urls", .value = "<file>", .lines = &.{"one URL a line, each of one scheme, host and port"} },
        .{ .short = "-X", .long = "--method", .value = "<method>", .lines = &.{"the method: GET, or POST with a body"} },
        .{ .short = "-H", .long = "--header", .value = "\"<n>: <v>\"", .lines = &.{"a header of each request; 16 at most"} },
        .{ .long = "--content-type", .value = "<type>", .lines = &.{"the header content-type"} },
        .{ .long = "--body", .value = "<text>", .lines = &.{"the body of each request"} },
        .{ .long = "--body-file", .value = "<file>", .lines = &.{"the body of each request, from a file of 1 MiB at most"} },
        .{ .long = "--grpc", .lines = &.{ "each request is a gRPC call over h2 or h3, whose message", "is the body; each response's grpc-status counts" } },
    } },
    .{ .title = "THE TRUST", .flags = &.{
        .{ .long = "--cacert", .value = "<file>", .lines = &.{"a PEM bundle in place of the system's trust store"} },
        .{ .long = "--pin", .value = "<sha256>", .lines = &.{"the SHA-256 of a server key's SubjectPublicKeyInfo"} },
        .{ .long = "--pin-only", .lines = &.{"judge no chain, date or name: trust the pinned keys alone"} },
    }, .note = &.{"An https URL is checked against the system's trust store. h3 needs an https URL."} },
    .{ .title = "THE WORKERS AND THE OUTPUT", .flags = &.{
        .{ .long = "--workers", .value = "<n>", .lines = &.{"the workers asked for; one a core at most"} },
        .{ .long = "--cpus", .value = "<list>", .lines = &.{"the core of each worker, as 2,3 or 2-5; no --workers"} },
        .{ .long = "--busy-poll", .lines = &.{"the workers never sleep, and each holds its core"} },
        .{ .long = "--format", .value = "<text|json>", .lines = &.{"the report as text, or as one JSON object"} },
        .{ .long = "--color", .value = "<when>", .lines = &.{ "auto, always or never: auto colors a terminal, unless", "NO_COLOR is set" } },
        .{ .long = "--progress", .value = "<form>", .lines = &.{ "live: one line redrawn in a terminal, the default there;", "lines: one line a second; none; each to stderr" } },
        .{ .short = "-h", .long = "--help", .lines = &.{"this text"} },
        .{ .short = "-V", .long = "--version", .lines = &.{"the version"} },
    } },
};

const values = [_][]const u8{
    "A rate is a whole number, or one with k or M: 40000, 40k, 1.5M.",
    "A time is a number and us, ms, s, m or h: 500ms, 30s, 2m. -d and --warmup take whole",
    "seconds, and a bare number is seconds.",
};

const exits = [_][]const u8{
    "0  the plan ran",
    "1  the plan could not start: no connection answered its preamble",
    "2  an argument was wrong",
    "3  the plan ran, and no request got a response",
};

const home = "https://github.com/c4milo/paila";

/// Writes the help: in color, laid out for a terminal, or as plain text.
pub fn write(version: []const u8, painted: bool, writer: *Writer) Writer.Error!void {
    assert(version.len > 0);
    try heading(version, painted, writer);
    try paragraph(&about, false, painted, writer);
    try title("USAGE", painted, writer);
    for (usages) |usage| try command(usage, painted, writer);
    try title("EXAMPLES", painted, writer);
    for (examples, 0..) |example, index| {
        if (index > 0) try writer.writeAll("\n");
        try comment(example.comment, painted, writer);
        try command(example.command, painted, writer);
    }
    for (groups) |group| try flags(&group, painted, writer);
    try title("VALUES", painted, writer);
    try paragraph(&values, false, painted, writer);
    try title("EXIT STATUS", painted, writer);
    for (exits) |line| try exit_line(line, painted, writer);
    try writer.writeAll("\n");
    if (painted) return paint.painted(writer, .dim, indent ++ home ++ "\n");
    try writer.writeAll(indent ++ home ++ "\n");
}

fn heading(version: []const u8, painted: bool, writer: *Writer) Writer.Error!void {
    if (!painted) return writer.print("paila {s}: {s}\n\n", .{ version, summary });
    try paint.badge(writer, .badge, .white, "paila");
    try writer.writeAll(" ");
    try paint.painted(writer, .dim, version);
    try paint.painted(writer, .dim, " · ");
    try paint.bold(writer, .violet, summary);
    try writer.writeAll("\n\n");
}

/// A section's title: a badge in a terminal, and capitals alone in plain text.
fn title(text: []const u8, painted: bool, writer: *Writer) Writer.Error!void {
    try writer.writeAll("\n");
    if (painted) try paint.badge(writer, .violet, .ink, text) else try writer.writeAll(text);
    try writer.writeAll("\n");
}

fn paragraph(lines: []const []const u8, dim: bool, painted: bool, writer: *Writer) Writer.Error!void {
    for (lines) |line| {
        try writer.writeAll(indent);
        if (painted) try prose(line, dim, writer) else try writer.writeAll(line);
        try writer.writeAll("\n");
    }
}

/// A line of prose in a terminal, with each flag that it names painted as a flag.
fn prose(line: []const u8, dim: bool, writer: *Writer) Writer.Error!void {
    var words = std.mem.splitScalar(u8, line, ' ');
    var first = true;
    while (words.next()) |word| {
        if (!first) try writer.writeAll(" ");
        first = false;
        const core = std.mem.trimEnd(u8, word, ",;:.");
        if (flag_named(core)) {
            try paint.painted(writer, .cyan, core);
            try text_of(word[core.len..], dim, writer);
        } else {
            try text_of(word, dim, writer);
        }
    }
}

/// Whether a word of prose is a flag: `-r`, `--seed`, and not `-` or `2-5`.
fn flag_named(word: []const u8) bool {
    return word.len > 1 and word[0] == '-' and (word[1] == '-' or std.ascii.isAlphabetic(word[1]));
}

fn text_of(text: []const u8, dim: bool, writer: *Writer) Writer.Error!void {
    if (text.len == 0) return;
    if (dim) return paint.painted(writer, .dim, text);
    try writer.writeAll(text);
}

/// A line of the exit statuses: its code in the color of what it says, then its words.
fn exit_line(line: []const u8, painted: bool, writer: *Writer) Writer.Error!void {
    assert(line.len > 1 and std.ascii.isDigit(line[0]));
    try writer.writeAll(indent);
    if (!painted) return writer.print("{s}\n", .{line});
    try paint.bold(writer, if (line[0] == '0') .green else if (line[0] == '2') .amber else .red, line[0..1]);
    try writer.print("{s}\n", .{line[1..]});
}

fn comment(text: []const u8, painted: bool, writer: *Writer) Writer.Error!void {
    try writer.writeAll(indent);
    if (painted) try paint.painted(writer, .dim, "# ") else try writer.writeAll("# ");
    if (painted) try paint.painted(writer, .dim, text) else try writer.writeAll(text);
    try writer.writeAll("\n");
}

/// A command, painted word by word in a terminal: the program, its flags, the placeholders, the
/// URLs and the rest.
fn command(text: []const u8, painted: bool, writer: *Writer) Writer.Error!void {
    try writer.writeAll(indent);
    var words = std.mem.splitScalar(u8, text, ' ');
    var first = true;
    while (words.next()) |word| {
        if (!first) try writer.writeAll(" ");
        if (painted) try word_painted(word, first, writer) else try writer.writeAll(word);
        first = false;
    }
    try writer.writeAll("\n");
}

fn word_painted(word: []const u8, first: bool, writer: *Writer) Writer.Error!void {
    if (first) return paint.bold(writer, .accent, word);
    if (std.mem.startsWith(u8, word, "-")) return paint.painted(writer, .cyan, word);
    if (std.mem.startsWith(u8, word, "<") or std.mem.startsWith(u8, word, "\"<")) return paint.painted(writer, .violet, word);
    if (std.mem.startsWith(u8, word, "[") or std.mem.eql(u8, word, "|")) return paint.painted(writer, .dim, word);
    if (std.mem.indexOf(u8, word, "://") != null) return paint.painted(writer, .green, word);
    try writer.writeAll(word);
}

fn flags(group: *const Group, painted: bool, writer: *Writer) Writer.Error!void {
    try title(group.title, painted, writer);
    for (group.flags) |flag| try flag_lines(&flag, painted, writer);
    if (group.note.len == 0) return;
    try writer.writeAll("\n");
    try paragraph(group.note, true, painted, writer);
}

/// A flag's names, its placeholder, and its first line of text in a column; its other lines
/// under that one.
fn flag_lines(flag: *const Flag, painted: bool, writer: *Writer) Writer.Error!void {
    assert(flag.lines.len > 0 and std.mem.startsWith(u8, flag.long, "--"));
    var columns: u32 = indent.len;
    try writer.writeAll(indent);
    if (flag.short.len > 0) {
        try name(flag.short, painted, writer);
        try writer.writeAll(name_separator);
        columns += @intCast(flag.short.len + name_separator.len);
    }
    try name(flag.long, painted, writer);
    columns += @intCast(flag.long.len);
    if (flag.value.len > 0) {
        try writer.writeAll(" ");
        if (painted) try paint.painted(writer, .violet, flag.value) else try writer.writeAll(flag.value);
        columns += @intCast(1 + flag.value.len);
    }
    assert(columns < flag_text_column);
    for (flag.lines, 0..) |line, index| {
        try writer.splatByteAll(' ', if (index == 0) flag_text_column - columns else flag_text_column);
        if (painted) try prose(line, false, writer) else try writer.writeAll(line);
        try writer.writeAll("\n");
    }
}

fn name(text: []const u8, painted: bool, writer: *Writer) Writer.Error!void {
    if (painted) return paint.painted(writer, .cyan, text);
    try writer.writeAll(text);
}

const testing = std.testing;

test "decision 33: the plain help lays out each section, and holds no escape" {
    var buffer: [constants.help_bytes_max]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try write("0.1.0", false, &writer);
    try testing.expectEqualStrings(@embedFile("testdata/help.txt"), writer.buffered());
}

test "decision 33: the help in a terminal paints each section and each word, as the plain one says" {
    var buffer: [constants.help_bytes_max]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try write("0.1.0", true, &writer);
    const painted = writer.buffered();
    // Bold: the name's badge and the summary, a badge for each section, the program's name in
    // each command, and each exit code.
    const bold_count = 2 + 4 + groups.len + usages.len + examples.len + exits.len;
    try testing.expectEqual(bold_count, std.mem.count(u8, painted, "\x1b[1;38;5;"));
    try testing.expect(std.mem.indexOf(u8, painted, "\x1b[1;38;5;205mpaila\x1b[0m \x1b[38;5;81m-r\x1b[0m ") != null);
    try testing.expect(std.mem.indexOf(u8, painted, "\x1b[38;5;81m--rate\x1b[0m \x1b[38;5;141m<rate>\x1b[0m") != null);
    try testing.expect(std.mem.indexOf(u8, painted, "\x1b[38;5;42mhttp://localhost:8080/\x1b[0m") != null);
    // A flag that a line of prose names, with its punctuation after it, and a range that is no
    // flag; and each exit code in its color.
    try testing.expect(std.mem.indexOf(u8, painted, "from \x1b[38;5;81m--seed\x1b[0m\n") != null);
    try testing.expect(std.mem.indexOf(u8, painted, "\x1b[38;5;81m--workers\x1b[0m\n") != null);
    try testing.expect(std.mem.indexOf(u8, painted, "time: 100/250ms;\n") != null);
    try testing.expect(std.mem.indexOf(u8, painted, "as 2,3 or 2-5; no") != null);
    try testing.expect(std.mem.indexOf(u8, painted, "\x1b[1;38;5;42m0\x1b[0m  the plan ran") != null);
    try testing.expect(std.mem.indexOf(u8, painted, "\x1b[1;38;5;215m2\x1b[0m  an argument") != null);
    // Each line, with its escapes and the spaces around it taken out, is the plain help's line,
    // but the first, which the badge lays out.
    var plain_buffer: [constants.help_bytes_max]u8 = undefined;
    var plain: Writer = .fixed(&plain_buffer);
    try write("0.1.0", false, &plain);
    var painted_lines = std.mem.splitScalar(u8, painted, '\n');
    var plain_lines = std.mem.splitScalar(u8, plain.buffered(), '\n');
    _ = painted_lines.next();
    _ = plain_lines.next();
    while (plain_lines.next()) |line| {
        var line_buffer: [constants.help_line_bytes_max]u8 = undefined;
        const bare = without_escapes(painted_lines.next().?, &line_buffer);
        try testing.expectEqualStrings(std.mem.trim(u8, line, " "), std.mem.trim(u8, bare, " "));
    }
    try testing.expectEqual(null, painted_lines.next());
}

test "decision 33: a word of prose is a flag when it starts with a dash and a letter or a dash" {
    try testing.expect(flag_named("-r") and flag_named("--seed") and flag_named("--warmup"));
    try testing.expect(!flag_named("-") and !flag_named("-1") and !flag_named("2-5") and !flag_named("r"));
}

/// `line` with each escape code taken out.
fn without_escapes(line: []const u8, buffer: []u8) []const u8 {
    var length: usize = 0;
    var index: usize = 0;
    while (index < line.len) {
        if (line[index] == escape_byte) {
            index = std.mem.indexOfScalarPos(u8, line, index, 'm').? + 1;
            continue;
        }
        buffer[length] = line[index];
        length += 1;
        index += 1;
    }
    return buffer[0..length];
}
