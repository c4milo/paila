//! One worker's queue (docs/design.md §6, decision 11): the requests whose planned instant came
//! while the window was full, oldest first. The caller owns the entries' memory, and a full queue
//! refuses.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");

/// A request that waits: its planned instant and the index of its URL. 16 bytes.
pub const Entry = struct {
    planned_ns: u64,
    url: u32,
};

pub const RequestQueue = struct {
    entries: []Entry,
    /// The index of the oldest entry, and the count of entries.
    head: u32,
    len: u32,

    pub fn init(entries: []Entry) RequestQueue {
        assert(entries.len > 0 and entries.len <= constants.queue_requests_max);
        return .{ .entries = entries, .head = 0, .len = 0 };
    }

    /// Adds `entry` behind each entry the queue holds, or returns false when the queue is full.
    pub fn push(queue: *RequestQueue, entry: Entry) bool {
        const capacity: u32 = @intCast(queue.entries.len);
        if (queue.len == capacity) return false;
        // Each entry was planned at or after the one before it.
        assert(queue.len == 0 or queue.newest().planned_ns <= entry.planned_ns);
        queue.entries[(queue.head + queue.len) % capacity] = entry;
        queue.len += 1;
        return true;
    }

    /// Takes the oldest entry, or null when the queue is empty.
    pub fn pop(queue: *RequestQueue) ?Entry {
        if (queue.len == 0) return null;
        const capacity: u32 = @intCast(queue.entries.len);
        const entry = queue.entries[queue.head];
        queue.head = (queue.head + 1) % capacity;
        queue.len -= 1;
        return entry;
    }

    fn newest(queue: *const RequestQueue) Entry {
        assert(queue.len > 0);
        const capacity: u32 = @intCast(queue.entries.len);
        return queue.entries[(queue.head + queue.len - 1) % capacity];
    }
};

comptime {
    assert(@sizeOf(Entry) == 16);
}

const testing = std.testing;

test "decision 11: the queue gives back its entries oldest first" {
    var entries: [4]Entry = undefined;
    var queue = RequestQueue.init(&entries);
    try testing.expectEqual(null, queue.pop());
    for (0..3) |index| try testing.expect(queue.push(.{ .planned_ns = 10 * index, .url = @intCast(index) }));
    try testing.expectEqual(0, queue.pop().?.planned_ns);
    try testing.expectEqual(10, queue.pop().?.planned_ns);
    try testing.expectEqual(1, queue.len);
}

test "decision 11: a full queue refuses, and takes again once an entry left" {
    var entries: [3]Entry = undefined;
    var queue = RequestQueue.init(&entries);
    for (0..3) |index| try testing.expect(queue.push(.{ .planned_ns = index, .url = 0 }));
    try testing.expect(!queue.push(.{ .planned_ns = 3, .url = 0 }));
    try testing.expectEqual(3, queue.len);
    try testing.expectEqual(0, queue.pop().?.planned_ns);
    try testing.expect(queue.push(.{ .planned_ns = 3, .url = 9 }));
    // The entries wrap around the end of their memory and keep their order.
    try testing.expectEqual(1, queue.pop().?.planned_ns);
    try testing.expectEqual(2, queue.pop().?.planned_ns);
    const last = queue.pop().?;
    try testing.expectEqual(3, last.planned_ns);
    try testing.expectEqual(9, last.url);
    try testing.expectEqual(null, queue.pop());
}
