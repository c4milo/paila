//! One worker's pacer (docs/design.md §6): it joins the schedule, the window and the queue, and
//! counts how each planned request ends. It is pure. The worker passes each instant, hands each
//! `Send` to a connection, and reports each end.
//!
//! INV-1 (design §2): each planned request ends answered, failed, refused or unanswered, and
//! until then it is in flight or in the queue. `assert_invariant` holds the pacer to it after
//! each call.
const std = @import("std");
const assert = std.debug.assert;
const schedule_module = @import("schedule.zig");
const request_queue = @import("request_queue.zig");
const window_module = @import("window.zig");

const Schedule = schedule_module.Schedule;
const RequestQueue = request_queue.RequestQueue;
const Window = window_module.Window;

/// A request to hand to a connection now.
pub const Send = struct {
    /// The worker's connection that has the free stream.
    connection: u32,
    planned_ns: u64,
    /// The index of the request's URL.
    url: u32,
    /// Whether the request waited in the queue. Its send lateness then holds that wait.
    queued: bool,
};

/// What became of the request that was due.
pub const Due = union(enum) {
    send: Send,
    /// The window was full, and the request waits in the queue: its planned instant.
    queued: u64,
    /// The window and the queue were full, and the request ends `refused`: its planned instant.
    refused: u64,
};

/// How a request that was sent ended.
pub const Outcome = enum { answered, failed };

pub const Counts = struct {
    planned: u64 = 0,
    answered: u64 = 0,
    failed: u64 = 0,
    refused: u64 = 0,
    unanswered: u64 = 0,
    /// The requests that waited in the queue, whatever became of them.
    queued: u64 = 0,
};

pub const Pacer = struct {
    pub const Options = struct {
        schedule: Schedule.Options,
        /// The URLs the requests ask for in turn.
        urls: u32,
        /// The requests one connection holds at once.
        streams: u16,
    };

    schedule: Schedule,
    window: Window,
    queue: RequestQueue,
    urls: u32,
    counts: Counts,

    /// `in_flight` holds one count for each connection of the worker, and `entries` is the
    /// queue's memory. Both stay the caller's, in place, while the pacer runs.
    pub fn init(pacer: *Pacer, options: *const Options, in_flight: []u16, entries: []request_queue.Entry) void {
        assert(options.urls > 0);
        pacer.* = .{
            .schedule = .init(&options.schedule),
            .window = .init(in_flight, options.streams),
            .queue = .init(entries),
            .urls = options.urls,
            .counts = .{},
        };
        pacer.assert_invariant();
    }

    /// The planned instant of the worker's next request, or null once the plan has no more.
    pub fn next_planned_ns(pacer: *const Pacer) ?u64 {
        return pacer.schedule.next_planned_ns();
    }

    /// Takes the next request when its planned instant is at or before `now_ns`, and says what
    /// became of it. Null when no request is due. The worker calls it until it returns null.
    pub fn next_due(pacer: *Pacer, now_ns: u64) ?Due {
        const planned_ns = pacer.schedule.next_planned_ns() orelse return null;
        if (planned_ns > now_ns) return null;
        const planned = pacer.schedule.take();
        pacer.counts.planned += 1;
        defer pacer.assert_invariant();
        const url: u32 = @intCast(planned.index % pacer.urls);
        // A request never passes one that waits: a queue with an entry means a full window.
        if (pacer.window.take()) |connection| {
            assert(pacer.queue.len == 0);
            return .{ .send = .{ .connection = connection, .planned_ns = planned_ns, .url = url, .queued = false } };
        }
        if (pacer.queue.push(.{ .planned_ns = planned_ns, .url = url })) {
            pacer.counts.queued += 1;
            return .{ .queued = planned_ns };
        }
        pacer.counts.refused += 1;
        return .{ .refused = planned_ns };
    }

    /// Counts the end of a request on `connection`. Its stream goes to the oldest request in the
    /// queue, which the worker hands to that connection at once, or else becomes free.
    pub fn finished(pacer: *Pacer, connection: u32, outcome: Outcome) ?Send {
        switch (outcome) {
            .answered => pacer.counts.answered += 1,
            .failed => pacer.counts.failed += 1,
        }
        defer pacer.assert_invariant();
        const waiting = pacer.queue.pop() orelse {
            pacer.window.give_back(connection);
            return null;
        };
        // The stream stays taken: it passes from the request that ended to the one that waited.
        assert(pacer.window.full());
        return .{ .connection = connection, .planned_ns = waiting.planned_ns, .url = waiting.url, .queued = true };
    }

    /// Whether the worker has no request in flight and none in the queue.
    pub fn idle(pacer: *const Pacer) bool {
        return pacer.window.total == 0 and pacer.queue.len == 0;
    }

    /// Whether the plan has no more requests and each one taken has ended.
    pub fn done(pacer: *const Pacer) bool {
        return pacer.schedule.next_planned_ns() == null and pacer.idle();
    }

    /// Ends the drain: each request in flight and each one in the queue ends `unanswered`. The
    /// worker calls it once the plan has no more requests. `visitor.unanswered(planned_ns)` is
    /// called for each request of the queue. The caller holds the planned instants of the
    /// requests in flight.
    pub fn abandon(pacer: *Pacer, visitor: anytype) void {
        assert(pacer.schedule.next_planned_ns() == null);
        pacer.counts.unanswered += pacer.window.total + pacer.queue.len;
        for (0..pacer.queue.entries.len) |_| {
            const entry = pacer.queue.pop() orelse break;
            visitor.unanswered(entry.planned_ns);
        }
        for (pacer.window.in_flight, 0..) |count, connection| {
            for (0..count) |_| pacer.window.give_back(@intCast(connection));
        }
        pacer.assert_invariant();
        assert(pacer.done());
    }

    /// INV-1: the requests planned are those that ended, those in flight and those in the queue.
    pub fn assert_invariant(pacer: *const Pacer) void {
        const counts = &pacer.counts;
        const ended = counts.answered + counts.failed + counts.refused + counts.unanswered;
        assert(counts.planned == ended + pacer.window.total + pacer.queue.len);
        // A request waits only while each stream is taken.
        assert(pacer.queue.len == 0 or pacer.window.full());
    }
};

const testing = std.testing;

/// The start and the URLs of the pacers the tests below make.
const test_start_ns = 1_000;
const test_urls = 3;

fn test_pacer(pacer: *Pacer, in_flight: []u16, entries: []request_queue.Entry, rate: u64, count: u64) void {
    pacer.init(&.{
        .schedule = .{ .start_ns = test_start_ns, .rate = rate, .count = count, .workers = 1, .worker = 0 },
        .urls = test_urls,
        .streams = 1,
    }, in_flight, entries);
}

test "design §6: a request is sent at its planned instant, and not before it" {
    var in_flight: [2]u16 = undefined;
    var entries: [2]request_queue.Entry = undefined;
    var pacer: Pacer = undefined;
    test_pacer(&pacer, &in_flight, &entries, 1_000, 5);
    try testing.expectEqual(1_000, pacer.next_planned_ns().?);
    try testing.expectEqual(null, pacer.next_due(999));
    const first = pacer.next_due(1_000).?.send;
    try testing.expectEqual(1_000, first.planned_ns);
    try testing.expect(!first.queued);
    try testing.expectEqual(0, first.url);
    // The next request is a millisecond later, and asks for the next URL.
    try testing.expectEqual(null, pacer.next_due(1_000_999));
    const second = pacer.next_due(1_001_000).?.send;
    try testing.expectEqual(1, second.url);
    try testing.expect(second.connection != first.connection);
}

test "design §6: with a full window a request waits, and with a full queue it is refused" {
    var in_flight: [1]u16 = undefined;
    var entries: [2]request_queue.Entry = undefined;
    var pacer: Pacer = undefined;
    test_pacer(&pacer, &in_flight, &entries, 1_000, 6);
    const late_ns = 1_000 + 10 * 1_000_000;
    try testing.expect(pacer.next_due(late_ns).? == .send);
    try testing.expectEqual(1_001_000, pacer.next_due(late_ns).?.queued);
    try testing.expectEqual(2_001_000, pacer.next_due(late_ns).?.queued);
    try testing.expectEqual(3_001_000, pacer.next_due(late_ns).?.refused);
    try testing.expectEqual(4, pacer.counts.planned);
    try testing.expectEqual(2, pacer.counts.queued);
    try testing.expectEqual(1, pacer.counts.refused);
    // The stream of the request that ends goes to the oldest request that waits.
    const next = pacer.finished(0, .answered).?;
    try testing.expect(next.queued);
    try testing.expectEqual(1_000 + 1_000_000, next.planned_ns);
    try testing.expectEqual(1, next.url);
    try testing.expectEqual(2_001_000, pacer.finished(0, .failed).?.planned_ns);
    try testing.expectEqual(null, pacer.finished(0, .answered));
    try testing.expectEqual(2, pacer.counts.answered);
    try testing.expectEqual(1, pacer.counts.failed);
    try testing.expect(pacer.idle() and !pacer.done());
}

/// What `abandon` tells of the queue's requests: their count, and the sum of their planned
/// instants. Test-only.
pub const Unanswered = struct {
    count: u64 = 0,
    planned_sum_ns: u64 = 0,

    pub fn unanswered(seen: *Unanswered, planned_ns: u64) void {
        seen.count += 1;
        seen.planned_sum_ns += planned_ns;
    }
};

test "design §2: the drain's end counts each request left as unanswered" {
    var in_flight: [1]u16 = undefined;
    var entries: [2]request_queue.Entry = undefined;
    var pacer: Pacer = undefined;
    test_pacer(&pacer, &in_flight, &entries, 1_000, 4);
    const late_ns = 1_000 + 10 * 1_000_000;
    for (0..4) |_| _ = pacer.next_due(late_ns).?;
    try testing.expectEqual(null, pacer.next_due(late_ns));
    try testing.expect(!pacer.done());
    var seen: Unanswered = .{};
    pacer.abandon(&seen);
    // One was in flight and two waited. The fourth was refused.
    try testing.expectEqual(3, pacer.counts.unanswered);
    // The visitor hears of the two that waited, each with its planned instant.
    try testing.expectEqual(2, seen.count);
    try testing.expectEqual(1_001_000 + 2_001_000, seen.planned_sum_ns);
    try testing.expectEqual(1, pacer.counts.refused);
    try testing.expect(pacer.done());
}
