//! How a number was made (docs/decisions.md, decision 22): the build mode, the system and the
//! CPU, which the report writes beside each result. The main thread reads them once, before the
//! workers start.
const std = @import("std");
const builtin = @import("builtin");
const report = @import("report");
const worker = @import("worker");
const constants = @import("constants.zig");
const memory = @import("memory.zig");

/// The build mode of this program, by its name in Zig.
pub const build = @tagName(builtin.mode);

/// Whether this build's numbers count: `-Drelease` alone (CLAUDE.md, Commands).
pub const measures = builtin.mode == .ReleaseSafe;

/// Reads the system's name and the CPU's model. `given` is the program's arguments, and
/// `worker_cores` the cores that `--cpus` named, or none.
pub fn read(io: std.Io, given: []const []const u8, started_unix_s: u64, worker_cores: []const u16) !report.Environment {
    return .{
        .build = build,
        .arguments = given,
        .started_unix_s = started_unix_s,
        .system = try system(),
        .cpu = try cpu_model(io),
        .cores = worker.cores_allowed(),
        .worker_cores = if (worker_cores.len == 0) null else worker_cores,
    };
}

/// The kernel's name, its release and the machine, as `uname` gives them: `Linux 6.17.0 x86_64`.
fn system() ![]const u8 {
    const names = std.posix.uname();
    const buffer = try memory.slice(u8, constants.system_name_bytes_max);
    return std.fmt.bufPrint(buffer, "{s} {s} {s}", .{
        std.mem.sliceTo(&names.sysname, 0),
        std.mem.sliceTo(&names.release, 0),
        std.mem.sliceTo(&names.machine, 0),
    }) catch "";
}

/// The CPU's model as Linux names it, or "" on another system or when the file names none.
fn cpu_model(io: std.Io) ![]const u8 {
    if (builtin.os.tag != .linux) return "";
    const buffer = try memory.slice(u8, constants.cpu_info_bytes_max);
    const bytes = std.Io.Dir.cwd().readFile(io, cpu_info_path, buffer) catch return "";
    return model_of(bytes);
}
const cpu_info_path = "/proc/cpuinfo";

/// The value of the first `model name` line of `/proc/cpuinfo`, or of the first `Model` line,
/// which an arm64 board has, or "" with neither.
pub fn model_of(cpu_info: []const u8) []const u8 {
    for ([_][]const u8{ "model name", "Model" }) |key| {
        var lines = std.mem.splitScalar(u8, cpu_info, '\n');
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, key)) continue;
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            // The key is the whole of the line's left side: `model name` is not `model`.
            if (std.mem.trim(u8, line[0..colon], " \t").len != key.len) continue;
            return std.mem.trim(u8, line[colon + 1 ..], " \t\r");
        }
    }
    return "";
}

test "decision 22: the CPU's model is the first model name of /proc/cpuinfo" {
    const x86 = "processor\t: 0\nmodel\t\t: 25\nmodel name\t: AMD EPYC 7763 64-Core Processor\nstepping\t: 1\nmodel name\t: other\n";
    try std.testing.expectEqualStrings("AMD EPYC 7763 64-Core Processor", model_of(x86));
    try std.testing.expectEqualStrings("Raspberry Pi 5", model_of("processor\t: 0\nBogoMIPS\t: 108.00\nModel\t\t: Raspberry Pi 5\n"));
    try std.testing.expectEqualStrings("", model_of("processor\t: 0\nmodel\t\t: 25\n"));
    // A key is the whole of a line's left side: `Model name` is not `Model`.
    try std.testing.expectEqualStrings("Pi", model_of("Model name\t: no\nModel\t\t: Pi\n"));
    try std.testing.expectEqualStrings("", model_of(""));
}

test "decision 22: the environment names the build, the system and the cores" {
    const held = try read(std.testing.io, &.{ "-r", "1" }, 7, &.{});
    try std.testing.expectEqualStrings(@tagName(builtin.mode), held.build);
    try std.testing.expect(held.system.len > 0 and held.cores >= 1);
    try std.testing.expectEqual(null, held.worker_cores);
    try std.testing.expectEqual(2, held.arguments.len);
    const placed = try read(std.testing.io, &.{}, 7, &.{ 2, 3 });
    try std.testing.expectEqualSlices(u16, &.{ 2, 3 }, placed.worker_cores.?);
}
