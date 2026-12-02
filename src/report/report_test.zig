//! The report's writers against one fixed result. `testdata/result.json` and
//! `testdata/result.txt` hold the bytes each writer must give. `tools/report_json_check.py` reads
//! the same JSON with the names and the arithmetic of colibri's `bench/report_latency.py`.
const std = @import("std");
const testing = std.testing;
const histogram = @import("histogram");
const report = @import("report.zig");

const Histogram = histogram.Histogram;

/// The five histograms of the fixed result, outside any stack frame: each is 136 KiB.
var latency: Histogram align(@alignOf(Histogram)) = undefined;
var from_send: Histogram align(@alignOf(Histogram)) = undefined;
var send_lateness: Histogram align(@alignOf(Histogram)) = undefined;
var send_lateness_not_queued: Histogram align(@alignOf(Histogram)) = undefined;
var queue_wait: Histogram align(@alignOf(Histogram)) = undefined;

const worker_cpu_ns = [_]u64{ 1_930_000_000, 1_900_000_000 };

/// The warm-up's second and the five measured ones: 200 requests planned in each.
const per_second = [_]report.Second{
    .{ .planned = 200, .answered = 199, .failed = 1, .queued = 3, .latency_sum_ns = 199 * 150_000, .latency_max_ns = 9_000_000, .lateness_max_ns = 800_000 },
    .{ .planned = 200, .answered = 200, .queued = 8, .latency_sum_ns = 200 * 101_000, .latency_max_ns = 2_104_000, .lateness_max_ns = 1_500_000 },
    .{ .planned = 200, .answered = 200, .latency_sum_ns = 200 * 101_000, .latency_max_ns = 101_000, .lateness_max_ns = 19_099 },
    .{ .planned = 200, .answered = 200, .latency_sum_ns = 200 * 101_000, .latency_max_ns = 101_000, .lateness_max_ns = 19_099 },
    .{ .planned = 200, .answered = 200, .latency_sum_ns = 200 * 101_000, .latency_max_ns = 50_000_000, .lateness_max_ns = 250_000 },
    .{ .planned = 200, .answered = 197, .failed = 1, .refused = 1, .unanswered = 1, .latency_sum_ns = 197 * 101_000, .latency_max_ns = 2_104_000, .lateness_max_ns = 4_209 },
};

/// A run of 200 requests a second for 5 s: 997 answered, one failed, one refused and one
/// unanswered, with 8 requests that waited in a queue.
fn fixed_result() report.Result {
    for ([_]*Histogram{ &latency, &from_send, &send_lateness, &send_lateness_not_queued, &queue_wait }) |values| values.init();
    for (0..987) |_| latency.record(101_000);
    for (0..9) |_| latency.record(2_104_000);
    latency.record(50_000_000);
    for (0..996) |_| from_send.record(96_000);
    from_send.record(48_500_000);
    for (0..900) |_| send_lateness.record(4_209);
    for (0..97) |_| send_lateness.record(19_099);
    send_lateness.record(1_500_000);
    for (0..900) |_| send_lateness_not_queued.record(4_209);
    for (0..90) |_| send_lateness_not_queued.record(19_099);
    for (0..2) |_| send_lateness_not_queued.record(250_000);
    for (0..8) |_| queue_wait.record(1_500_000);
    return .{
        .version = "0.1.0",
        .colibri_version = "0.25.0",
        .backend = "io_uring",
        .protocol = "h2",
        .rate = 200,
        .seconds = 5,
        .connections = 8,
        .streams = 16,
        .pattern = .even,
        .timeout_ns = 2_000_000_000,
        .opened_at_start = 8,
        .opened_after_start = 3,
        .method = "POST",
        .request_headers = 2,
        .body_bytes = 1_234,
        .workers_asked = 4,
        .workers = 2,
        .counts = .{ .planned = 1_000, .sent = 998, .answered = 997, .failed = 1, .refused = 1, .unanswered = 1, .queued = 8 },
        .warmup_seconds = 1,
        .warmup = .{ .planned = 200, .sent = 0, .answered = 199, .failed = 1, .refused = 0, .unanswered = 0, .queued = 3 },
        .per_second = &per_second,
        .total_ns = 5_200_000_000,
        .plan_ns = 5_000_000_000,
        .latency = &latency,
        .from_send = &from_send,
        .send_lateness = &send_lateness,
        .send_lateness_not_queued = &send_lateness_not_queued,
        .queue_wait = &queue_wait,
        .statuses = &.{ .{ .status = 200, .count = 996 }, .{ .status = 503, .count = 1 } },
        .errors = &.{ .{ .name = "closed", .count = 1 }, .{ .name = "queue full", .count = 1 }, .{ .name = "no response", .count = 1 } },
        .preamble_requests = 8,
        .preamble_ns = 2_100_000,
        .worker_cpu_ns = &worker_cpu_ns,
        // 11 of the 1,000 requests waited, 2 of them for a new connection, and 2 of the 992 sends
        // of the tool's own left 250 µs late: each is under a tenth, so no side was the limit,
        // and the tail is late.
        .limit = .none,
        .signals = .{ .sent_not_queued = 992, .late_not_queued = 2, .lateness_not_queued_p99_9_ns = 250_000, .planned = 1_000, .queued = 8, .refused = 1, .waited_for_connection = 2 },
        .environment = .{
            .build = "ReleaseSafe",
            .arguments = &.{ "-r", "200", "-d", "5s", "-c", "8", "-s", "16", "--http-version", "2", "--cpus", "2,3", "http://127.0.0.1:8080/a?b=\"c\"" },
            .started_unix_s = 1_796_181_152,
            .system = "Linux 6.17.0 x86_64",
            .cpu = "AMD EPYC 7763 64-Core Processor",
            .cores = 4,
            .worker_cores = &.{ 2, 3 },
        },
    };
}

/// Writes with `write`, and holds the bytes to `expected`.
fn expect_written(expected: []const u8, comptime write: anytype, value: anytype) !void {
    var buffer: [8192]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try write(value, &writer);
    try testing.expectEqualStrings(expected, writer.buffered());
}

test "design §11.1: the JSON of the fixed result" {
    const result = fixed_result();
    try expect_written(@embedFile("testdata/result.json"), report.write_json, &result);
}

test "design §11.2: the text of the fixed result" {
    const result = fixed_result();
    try expect_written(@embedFile("testdata/result.txt"), report.write_text, &result);
}

test "design §11.3: the progress line of one second" {
    const second: report.Progress = .{ .elapsed_s = 3, .sent = 119_987, .answered = 119_952, .rate = 39_996, .lateness_mean_ns = 5_000, .lateness_under_ns = 100_000 };
    try expect_written(@embedFile("testdata/progress.txt"), report.write_progress, &second);
    // A second that sent nothing, or sent past the last decade, names no bound.
    var unbounded = second;
    unbounded.lateness_under_ns = null;
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try report.write_progress(&unbounded, &writer);
    try testing.expect(std.mem.endsWith(u8, writer.buffered(), "lateness mean 5.00 µs\n"));
}

test "decision 29: the terminal's text of the fixed result" {
    const result = fixed_result();
    try expect_written(@embedFile("testdata/result_terminal.txt"), report.write_terminal, &result);
}

test "decision 29: the terminal's text holds the numbers of the plain text" {
    var result = fixed_result();
    var buffer: [8192]u8 = undefined;
    const painted = written(&buffer, report.write_terminal, &result);
    const numbers = [_][]const u8{
        "101 µs",
        "2.10 ms",
        "50.0 ms",
        "96.9 µs",
        "48.5 ms",
        "4.99 µs",
        "19.9 µs",
        "1.50 ms",
        "1,000",
        "191",
        "997",
        "1,234",
        "1.1%",
        "0.2%",
        "250 µs",
        "2.00 s",
        "0.38",
        "996",
        "11",
        "992",
        "io_uring",
        "AMD EPYC 7763 64-Core Processor",
        "Linux 6.17.0 x86_64",
        "LIMIT · NONE",
    };
    for (numbers) |number| {
        if (std.mem.indexOf(u8, painted, number) == null) return error.TestExpectedNumber;
    }
    // A verdict names its side in its badge, and a build that measures nothing says so.
    result.limit = .server;
    result.environment.build = "Debug";
    const server = written(&buffer, report.write_terminal, &result);
    try testing.expect(std.mem.indexOf(u8, server, "LIMIT · SERVER") != null);
    try testing.expect(std.mem.indexOf(u8, server, "Debug: its numbers are no measurement") != null);
    // The heading names a build that measures nothing in amber, beside the version.
    try testing.expect(std.mem.indexOf(u8, server, "\x1b[38;5;215mDebug\x1b[0m") != null);
}

test "decision 29: the live line erases itself and draws the plan's seconds" {
    var second: report.Progress = .{ .elapsed_s = 12, .sent = 479_976, .answered = 479_970, .rate = 39_998, .lateness_mean_ns = 3_000, .lateness_under_ns = 100_000, .latency_under_ns = 1_000_000 };
    var buffer: [512]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try report.write_progress_live(&second, 3, 60, &writer);
    try testing.expectEqualStrings(@embedFile("testdata/progress_live.txt"), writer.buffered());
    // 12 of 60 seconds fill 3 of the bar's 16 cells, and the line ends with no newline.
    try testing.expectEqual(3, std.mem.count(u8, writer.buffered(), "━"));
    try testing.expectEqual(13, std.mem.count(u8, writer.buffered(), "─"));
    try testing.expect(std.mem.indexOf(u8, writer.buffered(), "\n") == null);
    // 15 of 60 seconds fill a quarter of the bar exactly: 4 cells.
    second.elapsed_s = 15;
    writer = .fixed(&buffer);
    try report.write_progress_live(&second, 0, 60, &writer);
    try testing.expectEqual(4, std.mem.count(u8, writer.buffered(), "━"));
    // A second with no response names no p99.
    second.latency_under_ns = null;
    writer = .fixed(&buffer);
    try report.write_progress_live(&second, 0, 60, &writer);
    try testing.expect(std.mem.indexOf(u8, writer.buffered(), "p99") == null);
    try testing.expect(std.mem.indexOf(u8, writer.buffered(), "req/s") != null);
    writer = .fixed(&buffer);
    try report.erase_progress_live(&writer);
    try testing.expectEqualStrings("\r\x1b[2K", writer.buffered());
}

test "decision 32: past its plan, the live line keeps the bar full and says what it waits for" {
    const second: report.Progress = .{ .elapsed_s = 63, .sent = 2_400_000, .answered = 2_399_990, .rate = 0, .lateness_mean_ns = 0, .lateness_under_ns = null, .latency_under_ns = null };
    var buffer: [512]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try report.write_progress_live(&second, 0, 60, &writer);
    const plain = writer.buffered();
    try testing.expectEqual(16, std.mem.count(u8, plain, "━"));
    try testing.expect(std.mem.indexOf(u8, plain, "60\x1b[0m\x1b[38;5;245m/60 s") != null);
    try testing.expect(std.mem.indexOf(u8, plain, "2,399,990") != null);
    try testing.expect(std.mem.indexOf(u8, plain, " answered · waiting for the last responses") != null);
    try testing.expect(std.mem.indexOf(u8, plain, "req/s") == null);
}

test "decision 32: while the preambles run, each form says how many connections are ready" {
    var connecting: report.Connecting = .{ .elapsed_s = 3, .connections = 1_024, .ready = 412, .failed = 0 };
    var buffer: [512]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try report.write_connecting(&connecting, &writer);
    try testing.expectEqualStrings("  3 s  connecting  412 of 1,024 connections ready\n", writer.buffered());
    connecting.failed = 7;
    writer = .fixed(&buffer);
    try report.write_connecting(&connecting, &writer);
    try testing.expectEqualStrings("  3 s  connecting  412 of 1,024 connections ready, 7 failed\n", writer.buffered());
    writer = .fixed(&buffer);
    try report.write_connecting_live(&connecting, 1, &writer);
    const live = writer.buffered();
    try testing.expect(std.mem.startsWith(u8, live, "\r\x1b[2K"));
    try testing.expect(std.mem.indexOf(u8, live, "connecting") != null);
    try testing.expect(std.mem.indexOf(u8, live, "412\x1b[0m") != null);
    try testing.expect(std.mem.indexOf(u8, live, " of 1,024 connections ready") != null);
    try testing.expect(std.mem.indexOf(u8, live, "7 failed") != null);
    try testing.expect(std.mem.indexOf(u8, live, " · 3 s") != null);
    try testing.expect(std.mem.indexOf(u8, live, "\n") == null);
    // No failure, no word of it.
    connecting.failed = 0;
    writer = .fixed(&buffer);
    try report.write_connecting_live(&connecting, 1, &writer);
    try testing.expect(std.mem.indexOf(u8, writer.buffered(), "failed") == null);
}

/// The first bytes of what `write` gives for `result`, up to `buffer.len`.
fn written(buffer: []u8, comptime write: anytype, result: *const report.Result) []const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    write(result, &writer) catch {};
    return writer.buffered();
}

test "design §11.2: one connection and one worker are named in the singular, in each text" {
    var result = fixed_result();
    result.connections = 1;
    result.streams = 1;
    result.workers = 1;
    result.workers_asked = null;
    var buffer: [8192]u8 = undefined;
    try testing.expect(std.mem.indexOf(u8, written(&buffer, report.write_text, &result), ", 1 connection, 1 worker, ") != null);
    const painted = written(&buffer, report.write_terminal, &result);
    try testing.expect(std.mem.indexOf(u8, painted, " · 1 connection · 1 worker · ") != null);
}

test "design §11.1: a run whose requests were all answered has a success rate of exactly 1.0" {
    var buffer: [8192]u8 = undefined;
    var result = fixed_result();
    result.counts = .{ .planned = 997, .sent = 997, .answered = 997, .failed = 0, .refused = 0, .unanswered = 0, .queued = 0 };
    result.errors = &.{};
    result.statuses = &.{.{ .status = 200, .count = 997 }};
    result.workers_asked = null;
    result.limit = .none;
    // No timeout: the connected line names none.
    result.timeout_ns = null;
    // A plain GET: no request line.
    result.method = "GET";
    result.request_headers = 0;
    result.body_bytes = 0;
    // A run with no warm-up: one row for each measured second, and no warm-up line.
    result.warmup_seconds = 0;
    result.warmup = .{ .planned = 0, .sent = 0, .answered = 0, .failed = 0, .refused = 0, .unanswered = 0, .queued = 0 };
    result.per_second = per_second[1..];
    result.environment.worker_cores = null;
    result.environment.build = "Debug";
    result.environment.system = "";
    result.environment.cpu = "";
    // No send of the tool's own left late: no tail line.
    result.signals = .{ .sent_not_queued = 997, .late_not_queued = 0, .lateness_not_queued_p99_9_ns = 19_999, .planned = 997, .queued = 0, .refused = 0, .waited_for_connection = 0 };
    const json = written(&buffer, report.write_json, &result);
    try testing.expect(std.mem.find(u8, json, "\"successRate\": 1.0,\n") != null);
    try testing.expect(std.mem.find(u8, json, "\"errorDistribution\": {},\n") != null);
    try testing.expect(std.mem.find(u8, json, "\"statusCodeDistribution\": { \"200\": 997 },\n") != null);
    try testing.expect(std.mem.find(u8, json, "\"workersAsked\": null,\n") != null);
    try testing.expect(std.mem.find(u8, json, "\"warmup\": { \"seconds\": 0, \"requests\": { \"planned\": 0,") != null);
    try testing.expect(std.mem.find(u8, json, "{ \"second\": 1, \"warmup\": false, \"planned\": 200, \"answered\": 200,") != null);
    try testing.expect(std.mem.find(u8, json, "\"warmup\": true") == null);
    try testing.expect(std.mem.find(u8, json, "\"limit\": \"none\",\n") != null);
    try testing.expect(std.mem.find(u8, json, "\"workerCores\": null\n") != null);
    var text_buffer: [8192]u8 = undefined;
    const text = written(&text_buffer, report.write_text, &result);
    try testing.expect(std.mem.find(u8, text, ", 2 workers, io_uring\n") != null);
    try testing.expect(std.mem.find(u8, text, "  errors     none\n") != null);
    try testing.expect(std.mem.find(u8, text, "  warm-up  ") == null);
    try testing.expect(std.mem.find(u8, text, "  request  ") == null);
    try testing.expect(std.mem.find(u8, text, "  connected  8 at the start, 3 after it\n") != null);
    try testing.expect(std.mem.find(u8, json, "\"timeout\": null,\n    \"connectionsOpened\": { \"atStart\": 8, \"afterStart\": 3 },\n") != null);
    try testing.expect(std.mem.find(u8, json, "\"method\": \"GET\",\n    \"headers\": 0,\n    \"bodyBytes\": 0,\n") != null);
    try testing.expect(std.mem.find(u8, text, "  queue      0 requests waited\n") != null);
    try testing.expect(std.mem.find(u8, text, "  limit      none: 0.0% of the requests waited for a stream or a connection, and 0.0% of the tool's own sends left late\n") != null);
    try testing.expect(std.mem.find(u8, text, "  tail  ") == null);
    try testing.expect(std.mem.find(u8, text, " of the plan's time\n") != null);
    // Decision 22: a build that is no release says so in the heading and in a line of its own.
    try testing.expect(std.mem.startsWith(u8, text, "paila 0.1.0 (Debug): "));
    try testing.expect(std.mem.find(u8, text, "  machine    unknown system, 4 cores\n  build      Debug: its numbers are no measurement") != null);
}

test "decision 27: the queue's wait counts the requests that left the queue" {
    var text_buffer: [8192]u8 = undefined;
    var result = fixed_result();
    // 8 requests waited, and each left the queue.
    try testing.expect(std.mem.find(u8, written(&text_buffer, report.write_text, &result), "  queue      8 requests waited, p99 1.50 ms\n") != null);
    result.counts.queued = 20;
    try testing.expect(std.mem.find(u8, written(&text_buffer, report.write_text, &result), "  queue      20 requests waited, p99 1.50 ms of the 8 that left the queue\n") != null);
}

test "decision 25: each pattern has its words in the text and its members in the JSON" {
    var buffer: [8192]u8 = undefined;
    var text_buffer: [8192]u8 = undefined;
    var result = fixed_result();
    result.pattern = .{ .bursts = .{ .period_ns = 250_000_000, .count = 50 } };
    try testing.expect(std.mem.find(u8, written(&text_buffer, report.write_text, &result), "  offered    bursts of 50 each 250 ms for 5 s: 1,000 requests\n") != null);
    try testing.expect(std.mem.find(u8, written(&buffer, report.write_json, &result), "\"pattern\": { \"name\": \"bursts\", \"burstRequests\": 50, \"burstPeriod\": 0.250000000 },\n") != null);
    result.pattern = .{ .ramp = .{ .start_rate = 100, .end_rate = 900 } };
    try testing.expect(std.mem.find(u8, written(&text_buffer, report.write_text, &result), "  offered    100 to 900 req/s in a line for 5 s: ") != null);
    try testing.expect(std.mem.find(u8, written(&buffer, report.write_json, &result), "\"pattern\": { \"name\": \"ramp\", \"rateStart\": 100, \"rateEnd\": 900 },\n") != null);
    result.pattern = .{ .random = .{ .seed = 7 } };
    try testing.expect(std.mem.find(u8, written(&text_buffer, report.write_text, &result), "  offered    200 req/s at random instants of seed 7 for 5 s: ") != null);
    try testing.expect(std.mem.find(u8, written(&buffer, report.write_json, &result), "\"pattern\": { \"name\": \"random\", \"seed\": 7 },\n") != null);
    result.pattern = .even;
    try testing.expect(std.mem.find(u8, written(&buffer, report.write_json, &result), "\"pattern\": { \"name\": \"even\" },\n") != null);
}

test "design §11.1: a run with no request planned or none answered writes a rate of 0" {
    var buffer: [8192]u8 = undefined;
    var result = fixed_result();
    for ([_]*Histogram{ &latency, &from_send, &send_lateness, &send_lateness_not_queued, &queue_wait }) |values| values.init();
    result.counts = .{ .planned = 0, .sent = 0, .answered = 0, .failed = 0, .refused = 0, .unanswered = 0, .queued = 0 };
    result.statuses = &.{};
    var json = written(&buffer, report.write_json, &result);
    try testing.expect(std.mem.find(u8, json, "\"successRate\": 0.0,\n") != null);
    try testing.expect(std.mem.find(u8, json, "\"fastest\": 0.000000000,\n") != null);
    try testing.expect(std.mem.find(u8, json, "\"statusCodeDistribution\": {},\n") != null);
    result.counts.planned = 3;
    result.counts.refused = 3;
    json = written(&buffer, report.write_json, &result);
    try testing.expect(std.mem.find(u8, json, "\"successRate\": 0.000000,\n") != null);
    var text_buffer: [8192]u8 = undefined;
    const text = written(&text_buffer, report.write_text, &result);
    try testing.expect(std.mem.find(u8, text, "  latency    no value\n") != null);
    // Decision 27: requests that waited and never left the queue have no wait to show.
    var stuck = result;
    stuck.counts.queued = 8;
    var stuck_buffer: [8192]u8 = undefined;
    try testing.expect(std.mem.find(u8, written(&stuck_buffer, report.write_text, &stuck), "  queue      8 requests waited, and none of them left the queue\n") != null);
    try testing.expect(std.mem.find(u8, text, "  status     none\n") != null);
    result.limit = .tool;
    result.signals = .{ .sent_not_queued = 1_000, .late_not_queued = 234, .lateness_not_queued_p99_9_ns = 900_000, .planned = 3, .queued = 0, .refused = 3, .waited_for_connection = 0 };
    const tool = written(&text_buffer, report.write_text, &result);
    try testing.expect(std.mem.find(u8, tool, "  limit      the tool: 23.4% of its own sends left 100 µs late or more, and 10.0% names the tool\n") != null);
    // The verdict names the tool, so no tail line repeats it.
    try testing.expect(std.mem.find(u8, tool, "  tail  ") == null);
    try testing.expect(std.mem.find(u8, written(&buffer, report.write_json, &result), "\"lateShare\": 0.234, \"lateShareMax\": 0.100") != null);
    result.limit = .server;
    const server = written(&text_buffer, report.write_text, &result);
    try testing.expect(std.mem.find(u8, server, "  limit      the server: 100.0% of the requests waited for a stream or a connection, and 10.0% names the server (the tool: 23.4% late)\n") != null);
}

test "decision 31: a run with --grpc has its statuses in the JSON, the text and the terminal" {
    var buffer: [8192]u8 = undefined;
    var result = fixed_result();
    var grpc: report.Grpc = .{ .codes = @splat(0), .missing = 1 };
    grpc.codes[0] = 990;
    grpc.codes[14] = 6;
    result.grpc = grpc;
    const json = written(&buffer, report.write_json, &result);
    try testing.expect(std.mem.find(u8, json, "\n    \"grpcStatusDistribution\": { \"0\": 990, \"14\": 6, \"none\": 1 },\n") != null);
    const plain = written(&buffer, report.write_text, &result);
    try testing.expect(std.mem.find(u8, plain, "\n  status     200: 996, 503: 1\n  grpc       0 OK: 990, 14 UNAVAILABLE: 6, none: 1\n  errors") != null);
    const painted = written(&buffer, report.write_terminal, &result);
    try testing.expect(std.mem.find(u8, painted, "grpc") != null);
    try testing.expect(std.mem.find(u8, painted, "14 UNAVAILABLE") != null);
}
