//! paila: an open-loop HTTP load generator on colibri and Rotor (docs/design.md). This file is
//! the program's entry: it reads the command line and the URL file, finds the server's address,
//! and hands the run to `run.zig`.
const std = @import("std");
const stdx = @import("stdx");
const arguments = @import("arguments");
const urls = @import("urls");
const worker = @import("worker");

pub const constants = @import("constants.zig");

const files = struct {
    pub const entropy = @import("entropy.zig");
    pub const environment = @import("environment.zig");
    pub const memory = @import("memory.zig");
    pub const request_parts = @import("request_parts.zig");
    pub const resolve = @import("resolve.zig");
    pub const run = @import("run.zig");
    pub const run_ladder = @import("run_ladder.zig");
    pub const run_progress = @import("run_progress.zig");
    pub const run_summary = @import("run_summary.zig");
    pub const run_tls = @import("run_tls.zig");
    pub const system_clock = @import("system_clock.zig");
    pub const terminal = @import("terminal.zig");
    pub const trust_store = @import("trust_store.zig");
    pub const help = @import("help.zig");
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
    // With no argument, or with --help, the program prints its help (decision 33).
    const options = if (count == 0) arguments.Options{ .help = true } else arguments.parse(given[0..count], &refusal) catch |failure| {
        return refused(err, failure, &refusal);
    };
    if (options.help) {
        try files.help.write(init.io, init.environ_map, &options, out);
        return constants.exit_ran;
    }
    if (options.version) {
        try out.print("paila {s} (colibri {s}, {s})\n", .{ constants.version, constants.colibri_version, files.environment.build });
        return constants.exit_ran;
    }
    // Decision 22: a build with no -Drelease runs 20 times slower, and its output says so first.
    if (!files.environment.measures) {
        try err.print("paila: this is a {s} build: its numbers are no measurement, so build with -Drelease\n", .{files.environment.build});
        try err.flush();
    }
    return load(init, &options, given[0..count], out, err);
}

/// Reads the URLs, finds the server, and runs the plan.
fn load(init: std.process.Init, options: *const arguments.Options, given: []const []const u8, out: *Writer, err: *Writer) !u8 {
    const io = init.io;
    for (options.cores()) |core| {
        if (worker.core_allowed(core)) continue;
        try err.print("paila: --cpus: this process may not run on core {d}\n", .{core});
        return constants.exit_usage;
    }
    const bytes = options.url orelse (try read_urls(io, options.urls_file.?, err)) orelse return constants.exit_usage;
    const paths = try memory.slice([]const u8, urls.constants.urls_max);
    var line: urls.Refusal = .{};
    const parsed = urls.parse(bytes, paths, &line) catch |failure| {
        try err.print("paila: URL {d}: {s}\n", .{ line.line, urls.message(failure) });
        return constants.exit_usage;
    };
    // RFC 9114 §3.1: h3 runs over QUIC, which TLS secures.
    if (options.protocol == .h3 and parsed.origin.scheme != .https) return usage_error(err, "h3 needs an https URL", "");
    // The program's one random source, which cocuyo's queries and each TLS session draw from.
    var secure: files.entropy.SecureRandom = .{ .io = io };
    const address = files.resolve.address(io, &parsed.origin, secure.random().int(u64)) catch |failure| {
        try err.print("paila: {s}: {t}\n", .{ parsed.origin.host, failure });
        return constants.exit_usage;
    };
    // The program's one `stdx.crypto.Context`, which each TLS value holds. It and the random
    // source stay in this frame while the run lasts.
    const cpu_features: stdx.platform.CpuFeatures = .detect();
    const crypto = stdx.crypto.init(cpu_features, secure.random());
    var tls: ?worker.Tls = null;
    if (!try files.run_tls.make(io, options, &parsed.origin, init.environ_map, crypto, err, &tls)) return constants.exit_usage;
    const parts = (try files.request_parts.make(io, options, err)) orelse return constants.exit_usage;
    const context: files.run.Context = .{
        .io = io,
        .parts = parts,
        .out = out,
        .err = err,
        .cpu_features = cpu_features,
        .environment = try files.environment.read(io, given, files.system_clock.unix_seconds(io), options.cores()),
        .forms = files.terminal.forms(io, init.environ_map, options),
    };
    return run_protocol(tls, &context, options, &parsed, address);
}

/// The run over the run's protocol, with the narrow clients when `-s` allows them (decision 2 as
/// amended on 2026-12-04). Each h11 run's `-s` does.
fn run_protocol(tls: ?worker.Tls, context: *const files.run.Context, options: *const arguments.Options, parsed: *const urls.Parsed, address: worker.Address) !u8 {
    const narrow = worker.narrow(options.streams);
    return switch (options.protocol) {
        .h11 => files.run.run(worker.NarrowTcpWorker, .h11, tls, context, options, parsed, address),
        .h2 => if (narrow)
            files.run.run(worker.NarrowTcpWorker, .h2, tls, context, options, parsed, address)
        else
            files.run.run(worker.TcpWorker, .h2, tls, context, options, parsed, address),
        .h3 => if (narrow)
            files.run.run(worker.NarrowQuicWorker, .h3, tls, context, options, parsed, address)
        else
            files.run.run(worker.QuicWorker, .h3, tls, context, options, parsed, address),
    };
}

/// The whole URL file at `path`, or null once it has printed why the file cannot serve. A read
/// that fills the buffer may have left URLs in the file, and the tool skips no URL silently.
fn read_urls(io: std.Io, path: []const u8, err: *Writer) !?[]const u8 {
    const buffer = try memory.slice(u8, constants.urls_file_bytes_max);
    const bytes = std.Io.Dir.cwd().readFile(io, path, buffer) catch |failure| {
        try err.print("paila: {s}: {t}\n", .{ path, failure });
        return null;
    };
    if (bytes.len == buffer.len) {
        try err.print("paila: {s}: the file holds over {d} bytes\n", .{ path, buffer.len - 1 });
        return null;
    }
    return bytes;
}

/// Prints why the command line was refused (decision 27): the argument, the sentence of the
/// error, and for a refused value the form that its flag takes, with its limits.
fn refused(err: *Writer, failure: arguments.ParseError, refusal: *const arguments.Refusal) !u8 {
    const flag = refusal.flag orelse return usage_error(err, arguments.message(failure), refusal.argument);
    const form = arguments.form(flag);
    try err.print("paila: {s} {s}: {s}", .{ refusal.argument, refusal.value, arguments.message(failure) });
    // An error with a sentence of its own needs no form beside it.
    const generic = failure == error.InvalidValue or failure == error.OutOfRange;
    if (generic and form.len > 0) try err.print("; it takes {s}", .{form});
    try err.writeAll("\npaila: --help lists the flags\n");
    return constants.exit_usage;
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
