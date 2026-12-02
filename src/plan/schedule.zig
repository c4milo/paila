//! The plan of one worker (docs/design.md §5, decision 4). Request `i` of the whole plan has the
//! planned instant `start_ns + i * 10^9 / rate`, belongs to worker `i mod workers`, and asks for
//! URL `i mod urls`. Nothing a run does moves a planned instant: the schedule holds the next
//! index, and no reading of a clock.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const pattern_module = @import("pattern.zig");

const Pattern = pattern_module.Pattern;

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
        /// Where the planned instants are (decision 25).
        pattern: Pattern = .even,
    };

    start_ns: u64,
    rate: u64,
    count: u64,
    workers: u32,
    pattern: Pattern,
    /// The index of the next request this worker takes: `worker`, then each `workers` after it,
    /// and its planned instant.
    next: u64,
    next_ns: u64,
    /// The draws of this worker's gaps under `random`.
    gaps: pattern_module.Gaps,

    pub fn init(options: *const Options) Schedule {
        assert(options.rate > 0);
        assert(options.count <= constants.requests_max);
        assert(options.workers > 0 and options.worker < options.workers);
        var schedule: Schedule = .{
            .start_ns = options.start_ns,
            .rate = options.rate,
            .count = options.count,
            .workers = options.workers,
            .pattern = options.pattern,
            .next = options.worker,
            .next_ns = options.start_ns,
            .gaps = .init(if (options.pattern == .random) options.pattern.random.seed else 0, options.worker, options.workers, options.rate),
        };
        if (schedule.next < schedule.count) schedule.next_ns = schedule.instant_of_next();
        return schedule;
    }

    /// The planned instant of request `index` of the whole plan, for each pattern but `random`.
    pub fn planned_ns(schedule: *const Schedule, index: u64) u64 {
        assert(index < schedule.count);
        return schedule.start_ns + schedule.pattern.offset_ns(schedule.rate, index);
    }

    /// The planned instant of this worker's next request, or null once it has taken its last.
    pub fn next_planned_ns(schedule: *const Schedule) ?u64 {
        if (schedule.next >= schedule.count) return null;
        return schedule.next_ns;
    }

    /// Takes this worker's next request. The caller checked `next_planned_ns` first.
    pub fn take(schedule: *Schedule) Planned {
        assert(schedule.next < schedule.count);
        const taken: Planned = .{ .index = schedule.next, .planned_ns = schedule.next_ns };
        schedule.next += schedule.workers;
        if (schedule.next < schedule.count) schedule.next_ns = schedule.instant_of_next();
        assert(schedule.next >= schedule.count or schedule.next_ns >= taken.planned_ns);
        return taken;
    }

    /// The planned instant of request `next`: a function of its index, or under `random` the
    /// instant of this worker's request before it and one more gap.
    fn instant_of_next(schedule: *Schedule) u64 {
        if (schedule.pattern != .random) return schedule.planned_ns(schedule.next);
        return schedule.next_ns + schedule.gaps.next_ns();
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

test "decision 25: a worker's random instants never go back, and two schedules of one seed agree" {
    const options: Schedule.Options = .{ .start_ns = 1_000, .rate = 10_000, .count = 20_000, .workers = 2, .worker = 1, .pattern = .{ .random = .{ .seed = 3 } } };
    var first = Schedule.init(&options);
    var again = Schedule.init(&options);
    var before: u64 = options.start_ns;
    var taken: u64 = 0;
    while (first.next_planned_ns()) |planned_ns| : (taken += 1) {
        try testing.expectEqual(planned_ns, again.next_planned_ns().?);
        try testing.expect(planned_ns >= before);
        before = planned_ns;
        try testing.expectEqual(planned_ns, first.take().planned_ns);
        _ = again.take();
    }
    try testing.expectEqual(10_000, taken);
    // 10,000 requests of one worker at a mean gap of 200 µs end near 2 s, within 5%.
    try testing.expect(before > 1_900_000_000 and before < 2_100_000_000);
}

test "decision 25: a schedule of bursts gives each worker its share of a burst at one instant" {
    const workers = 2;
    var schedules: [workers]Schedule = undefined;
    for (&schedules, 0..) |*schedule, worker| {
        schedule.* = Schedule.init(&.{ .start_ns = 50, .rate = 1, .count = 12, .workers = workers, .worker = @intCast(worker), .pattern = .{ .bursts = .{ .period_ns = 1_000, .count = 4 } } });
    }
    for (0..12) |index| {
        const planned = schedules[index % workers].take();
        try testing.expectEqual(index, planned.index);
        try testing.expectEqual(50 + (index / 4) * 1_000, planned.planned_ns);
    }
}
