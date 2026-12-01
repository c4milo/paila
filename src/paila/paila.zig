//! paila: a fixed-rate HTTP load generator on colibri and Rotor (docs/design.md). This file is
//! the program's entry: it reads the command line and the URL file, finds the server's address,
//! and hands the run to `run.zig`.
const std = @import("std");
const stdx = @import("stdx");
const arguments = @import("arguments");
const urls = @import("urls");
const worker = @import("worker");

pub const constants = @import("constants.zig");

const files = struct {
    pub const memory = @import("memory.zig");
    pub const resolve = @import("resolve.zig");
    pub const run = @import("run.zig");
    pub const run_progress = @import("run_progress.zig");
    pub const run_summary = @import("run_summary.zig");
    pub const system_clock = @import("system_clock.zig");
    pub const usage = @import("usage.zig");
};

const memory = files.memory;
const Writer = std.Io.Writer;

comptime {
    // On Linux each `memset` call of a Zig 0.16 program runs compiler_rt's, which writes one byte
    // at a time: the 0xAA fill of a large `undefined` value in a safe build, and each `@memset`
    // that the compiler does not write in place. The program owns the symbol, so it exports
    // stdx's, which writes a vector at a time (pepegrillo's docs/performance, "Copies and fills").
    if (stdx.platform.memset_applies) @export(&stdx.platform.memset, .{ .name = "memset" });
}

pub fn main(init: std.process.Init) !void {
    var out_buffer: [constants.output_buffer_bytes]u8 = undefined;
    var err_buffer: [constants.output_buffer_bytes]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(init.io, &out_buffer);
    var err = std.Io.File.stderr().writerStreaming(init.io, &err_buffer);
    const status = start(init, &out.interface, &err.interface) catch |failure| failed: {
        err.interface.print("paila: {t}\n", .{failure}) catch {};
        break :failed constants.exit_not_started;
    };
    out.interface.flush() catch {};
    err.interface.flush() catch {};
    std.process.exit(status);
}

/// Reads the command line, and runs what it asks for. Returns the exit status.
fn start(init: std.process.Init, out: *Writer, err: *Writer) !u8 {
    var given: [constants.arguments_max][]const u8 = undefined;
    var count: usize = 0;
    var iterator = std.process.Args.Iterator.init(init.minimal.args);
    _ = iterator.next();
    while (iterator.next()) |argument| : (count += 1) {
        if (count == given.len) return usage_error(err, "too many arguments", "");
        given[count] = argument;
    }
    var refusal: arguments.Refusal = .{};
    const options = arguments.parse(given[0..count], &refusal) catch |failure| {
        return usage_error(err, arguments.message(failure), refusal.argument);
    };
    if (options.help) {
        try out.writeAll(files.usage.text);
        return constants.exit_ran;
    }
    if (options.version) {
        try out.print("paila {s} (colibri {s})\n", .{ constants.version, constants.colibri_version });
        return constants.exit_ran;
    }
    return load(init.io, &options, out, err);
}

/// Reads the URLs, finds the server, and runs the plan.
fn load(io: std.Io, options: *const arguments.Options, out: *Writer, err: *Writer) !u8 {
    const bytes = options.url orelse read: {
        const room = try memory.slice(u8, constants.urls_file_bytes_max);
        break :read std.Io.Dir.cwd().readFile(io, options.urls_file.?, room) catch |failure| {
            try err.print("paila: {s}: {t}\n", .{ options.urls_file.?, failure });
            return constants.exit_usage;
        };
    };
    const paths = try memory.slice([]const u8, urls.constants.urls_max);
    var line: urls.Refusal = .{};
    const parsed = urls.parse(bytes, paths, &line) catch |failure| {
        try err.print("paila: URL {d}: {s}\n", .{ line.line, urls.message(failure) });
        return constants.exit_usage;
    };
    // What this build speaks: steps 7 and 8 of docs/design.md add TLS and h3.
    if (options.protocol == .h3) return usage_error(err, "this build speaks h11 and h2: h3 is step 8 of docs/design.md", "");
    if (parsed.origin.scheme == .https) return usage_error(err, "this build speaks cleartext alone: TLS is step 7 of docs/design.md", "");
    const address = files.resolve.address(io, &parsed.origin) catch |failure| {
        try err.print("paila: {s}: {t}\n", .{ parsed.origin.host, failure });
        return constants.exit_usage;
    };
    const context: files.run.Context = .{ .io = io, .out = out, .err = err };
    return switch (options.protocol) {
        .h11 => files.run.run(worker.H11Worker, .h11, &context, options, &parsed, address),
        .h2 => files.run.run(worker.H2Worker, .h2, &context, options, &parsed, address),
        .h3 => unreachable,
    };
}

fn usage_error(err: *Writer, message: []const u8, argument: []const u8) !u8 {
    if (argument.len > 0) {
        try err.print("paila: {s}: {s}\n", .{ argument, message });
    } else try err.print("paila: {s}\n", .{message});
    try err.writeAll("paila: --help lists the flags\n");
    return constants.exit_usage;
}

test {
    std.testing.refAllDecls(files);
}
