//! What a run prints (docs/design.md §11): the JSON whose first four members
//! `bench/report_latency.py` of colibri reads as it reads oha's, the text summary for a person,
//! and the progress line. Each writer takes a `Result` that the main thread filled, and writes
//! through a `*std.Io.Writer`. The module measures nothing and allocates nothing.
const std = @import("std");
const assert = std.debug.assert;
const histogram = @import("histogram");
const verdict = @import("verdict");

pub const constants = @import("constants.zig");

const files = struct {
    pub const report_format = @import("report_format.zig");
    pub const report_json = @import("report_json.zig");
    pub const report_text = @import("report_text.zig");
    pub const report_paint = @import("report_paint.zig");
    pub const report_terminal = @import("report_terminal.zig");
    pub const report_grpc = @import("report_grpc.zig");
    pub const report_help = @import("report_help.zig");
    pub const report_ladder = @import("report_ladder.zig");
};

/// How the planned requests of a run ended (docs/design.md §2).
pub const Counts = struct {
    planned: u64,
    /// The requests that the tool handed to the kernel.
    sent: u64,
    answered: u64,
    failed: u64,
    refused: u64,
    unanswered: u64,
    /// The requests that waited in a queue, whatever became of them.
    queued: u64,
};

/// The answered requests of each gRPC status under `--grpc` (decision 31).
pub const Grpc = files.report_grpc.Grpc;

/// The responses that carried one status.
pub const StatusCount = struct { status: u16, count: u64 };

/// The requests that ended with no response for one named cause.
pub const ErrorCount = struct { name: []const u8, count: u64 };

/// How the planned requests of one step of a ladder ended (decision 34).
pub const StepRequests = struct {
    planned: u64,
    answered: u64,
    failed: u64,
    refused: u64,
    unanswered: u64,
    queued: u64,
};

/// One step of a ladder, as the output writes it (decision 34).
pub const LadderStep = struct {
    rate: u64,
    seconds: u32,
    /// The step's warm-up: the first step's alone has one.
    warmup_seconds: u32,
    /// Whether the step held under the bound, or the rule it broke; null with no bound.
    verdict: ?verdict.StepVerdict,
    requests: StepRequests,
    /// From the step's first measured instant to its plan's end or its last response.
    total_ns: u64,
    /// No response had a status past `ladder_status_max`.
    statuses_under_max: bool,
    latency_p50_ns: u64,
    latency_p99_ns: u64,
    latency_p99_9_ns: u64,
    limit: verdict.Limit,
    /// The time from the step's last planned instant to its drain's end.
    drain_ns: u64,
    /// The nanoseconds since 1970 at the step's first measured instant (decision 34 as amended).
    started_unix_ns: u64,
    /// The members of a run that describe the step alone, as `Result` names them.
    statuses: []const StatusCount,
    errors: []const ErrorCount,
    send_lateness_not_queued: OwnPercentiles,
    signals: verdict.Signals,
    worker_cpu_ns: []const u64,
    /// The time of each response of the step from its planned instant, as `Result.latency` holds
    /// the reported step's (decision 34 as amended on 2026-12-20).
    latency: *const histogram.Histogram,

    /// The requests that ended in a second of the step's time, as oha counts its rate, in
    /// thousandths.
    pub fn reached_milli(step: *const LadderStep) u64 {
        assert(step.total_ns > 0);
        const ended = step.requests.answered + step.requests.failed;
        return @intCast(@as(u128, ended) * constants.ns_per_s * constants.per_mille / step.total_ns);
    }
};

/// The percentiles that the output writes of one of the tool's own histograms, and its greatest
/// value.
pub const OwnPercentiles = struct { p50_ns: u64, p99_ns: u64, p99_9_ns: u64, max_ns: u64 };

/// `--bound`: a percentile's name, as `p99`, and a time (decision 34).
pub const Bound = struct { percentile: []const u8, ns: u64 };

/// The steps of a ladder that ran (decision 34): the step that the run's other members describe,
/// the highest step that held, and why the ladder stopped. With no bound, the last two are null.
pub const Ladder = struct {
    bound: ?Bound,
    steps: []const LadderStep,
    reported: u32,
    highest_held: ?u32,
    stopped_by: ?[]const u8,

    /// The rows of `perSecond` that step `index` holds: its warm-up's and its plan's.
    pub fn rows(ladder: *const Ladder, index: usize) usize {
        const step = &ladder.steps[index];
        return step.warmup_seconds + step.seconds;
    }
};

/// One run, as the main thread adds it up from its workers.
pub const Result = struct {
    version: []const u8,
    colibri_version: []const u8,
    /// Rotor's backend: `io_uring`, `epoll` or `kqueue`.
    backend: []const u8,
    protocol: []const u8,
    rate: u64,
    seconds: u32,
    connections: u32,
    streams: u16,
    /// Where the planned instants were (decision 25).
    pattern: Pattern,
    /// The steps of a ladder, or null for a run of one rate (decision 34). The other members
    /// describe the step that `ladder.reported` names, but `per_second`.
    ladder: ?Ladder = null,
    /// The timeout of a request, or null (decision 26), and the connections that the clients
    /// opened in the preamble and after it.
    timeout_ns: ?u64,
    opened_at_start: u64,
    opened_after_start: u64,
    /// What each request carries (decision 24): its method, its headers of the command line and
    /// of `--grpc`, and the bytes of its body.
    method: []const u8,
    request_headers: u32,
    body_bytes: u64,
    /// The workers that `--workers` asked for, or null with no flag, and the workers run.
    workers_asked: ?u32,
    workers: u32,
    counts: Counts,
    /// The warm-up before the measured seconds, and how its requests ended (decision 23).
    warmup_seconds: u32,
    warmup: Counts,
    /// One row for each second of the plan, the warm-up's first. A ladder's rows are those of
    /// each step that ran, one step after another.
    per_second: []const Second,
    /// From the start of the measured seconds to the plan's end or the last response, whichever
    /// is later, and the time of the measured seconds alone.
    total_ns: u64,
    plan_ns: u64,
    latency: *const histogram.Histogram,
    /// The response's end minus the send instant: what a tool that times from the send reports.
    from_send: *const histogram.Histogram,
    send_lateness: *const histogram.Histogram,
    send_lateness_not_queued: *const histogram.Histogram,
    queue_wait: *const histogram.Histogram,
    /// Each status with a response, in rising order, and each cause with a count over 0.
    statuses: []const StatusCount,
    /// Under `--grpc`, the requests of each gRPC status, and null for a run without it
    /// (decision 31).
    grpc: ?Grpc = null,
    errors: []const ErrorCount,
    /// The requests of the preamble, one a connection, and the time they took together.
    preamble_requests: u32,
    preamble_ns: u64,
    /// The CPU time of each worker, over the plan and the drain.
    worker_cpu_ns: []const u64,
    limit: verdict.Limit,
    /// What the verdict read, which the output writes beside it (decision 21).
    signals: verdict.Signals,
    environment: Environment,

    /// The requests that ended with a response or with a named failure, which oha counts in
    /// its rate.
    pub fn ended(result: *const Result) u64 {
        return result.counts.answered + result.counts.failed;
    }
};

/// One second of a run, for `--progress`.
/// The pattern of a plan's instants, with what the output writes of it (decision 25).
pub const Pattern = union(enum) {
    even,
    bursts: struct { period_ns: u64, count: u64 },
    ramp: struct { start_rate: u64, end_rate: u64 },
    random: struct { seed: u64 },
};

/// What the requests planned in one second did (decision 23).
pub const Second = struct {
    planned: u64 = 0,
    answered: u64 = 0,
    failed: u64 = 0,
    refused: u64 = 0,
    unanswered: u64 = 0,
    queued: u64 = 0,
    latency_sum_ns: u64 = 0,
    latency_max_ns: u64 = 0,
    lateness_max_ns: u64 = 0,
};

/// How a number was made, which the output records beside it (decision 22). Each text is the
/// caller's, read from the build or the system, and may hold any byte.
pub const Environment = struct {
    /// The build mode: `ReleaseSafe` for a number, `Debug` for a check.
    build: []const u8,
    /// The program's arguments as they were given, the URL among them.
    arguments: []const []const u8,
    /// The seconds since 1970 at the start of the program.
    started_unix_s: u64,
    /// The system's name, release and machine, and the CPU's model, or "" when unknown.
    system: []const u8,
    cpu: []const u8,
    /// The cores the process may run on.
    cores: u32,
    /// The core each worker is held to, when `--cpus` names them.
    worker_cores: ?[]const u16,
};

pub const Progress = struct {
    /// The whole seconds since the start.
    elapsed_s: u32,
    /// The requests sent and answered since the start.
    sent: u64,
    answered: u64,
    /// The requests sent in the last second.
    rate: u64,
    /// The mean send lateness of the last second, and the decade under which 99.9% of its
    /// requests left. Null when the second sent none, or when some left past the last decade.
    lateness_mean_ns: u64,
    lateness_under_ns: ?u64,
    /// The decade under which 99% of the last second's latencies fell, or null (decision 29).
    latency_under_ns: ?u64 = null,
};

/// The connections while their preambles run, which the progress shows until the plan starts
/// (decision 32).
pub const Connecting = struct {
    /// The whole seconds since the workers started.
    elapsed_s: u32,
    connections: u64,
    /// The connections whose preamble got a response, and those whose preamble failed.
    ready: u64,
    failed: u64,
};

/// The help of `--help`, and of no argument (decision 33).
pub const write_help = files.report_help.write;
pub const write_json = files.report_json.write;
pub const write_text = files.report_text.write;
pub const write_progress = files.report_text.write_progress;
pub const write_connecting = files.report_text.write_connecting;
pub const write_terminal = files.report_terminal.write;
pub const write_progress_live = files.report_terminal.write_progress_live;
pub const write_connecting_live = files.report_terminal.write_connecting_live;
pub const erase_progress_live = files.report_terminal.erase_progress_live;

test {
    std.testing.refAllDecls(files);
    _ = @import("report_test.zig");
}
