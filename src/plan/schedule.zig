//! The plan of one worker (docs/design.md §5, decision 4). Request `i` of the whole plan has the
//! planned instant `start_ns + i * 10^9 / rate`, belongs to worker `i mod workers`, and asks for
//! URL `i mod urls`. Nothing a run does moves a planned instant: the schedule holds the next
//! index, and no reading of a clock.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");

/// One request of the plan.
pub const Planned = struct {
    /// The request's place in the whole plan, over all workers.
    index: u64,
    planned_ns: u64,
};

pub const Schedule = struct {
    pub const Options = struct {
        /// The instant of request 0, on the workers' clock.
        start_ns: u64,
        /// The requests a second of all workers together.
        rate: u64,
        /// The requests of the whole plan.
        count: u64,
        workers: u32,
        /// Which of the workers this schedule is for.
        worker: u32,
    };

    start_ns: u64,
    rate: u64,
    count: u64,
    workers: u32,
    /// The index of the next request this worker takes: `worker`, then each `workers` after it.
    next: u64,

    pub fn init(options: *const Options) Schedule {
        assert(options.rate > 0);
        assert(options.count <= constants.requests_max);
        assert(options.workers > 0 and options.worker < options.workers);
        return .{
            .start_ns = options.start_ns,
            .rate = options.rate,
            .count = options.count,
            .workers = options.workers,
            .next = options.worker,
        };
    }

    /// The planned instant of request `index` of the whole plan. The product is taken in 128
    /// bits, so no index of a plan overflows, and no error adds up from one request to the next.
    pub fn planned_ns(schedule: *const Schedule, index: u64) u64 {
        assert(index < schedule.count);
        const offset_ns = @as(u128, index) * constants.ns_per_s / schedule.rate;
        return schedule.start_ns + @as(u64, @intCast(offset_ns));
    }

    /// The planned instant of this worker's next request, or null once it has taken its last.
    pub fn next_planned_ns(schedule: *const Schedule) ?u64 {
        if (schedule.next >= schedule.count) return null;
        return schedule.planned_ns(schedule.next);
    }

    /// Takes this worker's next request. The caller checked `next_planned_ns` first.
    pub fn take(schedule: *Schedule) Planned {
        assert(schedule.next < schedule.count);
        const taken: Planned = .{ .index = schedule.next, .planned_ns = schedule.planned_ns(schedule.next) };
        schedule.next += schedule.workers;
        return taken;
    }

    /// The requests of the whole plan that belong to this worker.
    pub fn worker_count(schedule: *const Schedule, worker: u32) u64 {
        assert(worker < schedule.workers);
        if (schedule.count <= worker) return 0;
        return (schedule.count - worker - 1) / schedule.workers + 1;
    }
};

const testing = std.testing;

test "design §5: request i is planned at the start plus i seconds over the rate" {
    const schedule = Schedule.init(&.{ .start_ns = 500, .rate = 40_000, .count = 200_000, .workers = 1, .worker = 0 });
    try testing.expectEqual(500, schedule.planned_ns(0));
    try testing.expectEqual(500 + 25_000, schedule.planned_ns(1));
    try testing.expectEqual(500 + 1_000_000_000, schedule.planned_ns(40_000));
    try testing.expectEqual(500 + 4_999_975_000, schedule.planned_ns(199_999));
}

test "design §5: a rate that does not divide a second adds no error from request to request" {
    const schedule = Schedule.init(&.{ .start_ns = 0, .rate = 3, .count = 3_000_001, .workers = 1, .worker = 0 });
    try testing.expectEqual(333_333_333, schedule.planned_ns(1));
    try testing.expectEqual(666_666_666, schedule.planned_ns(2));
    try testing.expectEqual(1_000_000_000, schedule.planned_ns(3));
    // A sum of 333,333,333 ns steps would be 1 ms early here.
    try testing.expectEqual(1_000_000 * constants.ns_per_s, schedule.planned_ns(3_000_000));
}

test "design §5: the last index of the largest plan does not overflow" {
    const count = constants.requests_max;
    const schedule = Schedule.init(&.{ .start_ns = 7, .rate = 10_000_000, .count = count, .workers = 1, .worker = 0 });
    try testing.expectEqual(7 + (count - 1) * 100, schedule.planned_ns(count - 1));
}

test "design §5: the workers together take each request once, evenly spaced" {
    const workers = 3;
    const count = 1_000;
    var schedules: [workers]Schedule = undefined;
    for (&schedules, 0..) |*schedule, worker| {
        schedule.* = Schedule.init(&.{ .start_ns = 0, .rate = 7_000, .count = count, .workers = workers, .worker = @intCast(worker) });
    }
    var taken: u64 = 0;
    for (0..count) |index| {
        const schedule = &schedules[index % workers];
        const planned = schedule.take();
        try testing.expectEqual(index, planned.index);
        try testing.expectEqual(index * constants.ns_per_s / 7_000, planned.planned_ns);
        taken += 1;
    }
    for (&schedules, 0..) |*schedule, worker| {
        try testing.expectEqual(null, schedule.next_planned_ns());
        // 1,000 requests over 3 workers: 334, 333 and 333.
        try testing.expectEqual(@as(u64, if (worker == 0) 334 else 333), schedule.worker_count(@intCast(worker)));
    }
    try testing.expectEqual(count, taken);
}

test "design §5: a worker past the plan's count has no request" {
    var schedule = Schedule.init(&.{ .start_ns = 0, .rate = 1, .count = 2, .workers = 4, .worker = 3 });
    try testing.expectEqual(null, schedule.next_planned_ns());
    try testing.expectEqual(0, schedule.worker_count(3));
    try testing.expectEqual(1, schedule.worker_count(1));
}
