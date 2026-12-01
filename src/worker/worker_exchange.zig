//! The requests of a worker (docs/design.md §6 and §7): it hands each one to a connection's
//! client, stamps its send instant, and counts how it ends. Each function takes the worker, so
//! the worker's type keeps its calls short (`worker.zig`).
const std = @import("std");
const assert = std.debug.assert;
const colibri = @import("colibri");
const plan = @import("plan");
const constants = @import("constants.zig");
const ErrorKind = @import("error_kind.zig").ErrorKind;

const client = colibri.client;

/// Takes each request whose planned instant came, and hands it to a connection, to the queue, or
/// to the count of refusals.
pub fn take_due(worker: anytype) void {
    const most = worker.pacer.schedule.worker_count(worker.options.worker);
    for (0..most + 1) |_| {
        const due = worker.pacer.next_due(worker.now_ns) orelse return;
        worker.local.planned += 1;
        switch (due) {
            .send => |send| dispatch(worker, send),
            .queued => {},
            .refused => worker.tally.count_error(.queue_full),
        }
    }
    unreachable;
}

/// Hands `send` to its connection's client. A request that the client refuses ends `invalid`,
/// and its stream goes to the next request that waits.
pub fn dispatch(worker: anytype, send: plan.Send) void {
    var next: ?plan.Send = send;
    for (0..worker.pacer.queue.entries.len + 1) |_| {
        const current = next orelse return;
        const connection = &worker.memory.connections[current.connection];
        if (hand(worker, connection, &current, false)) return;
        worker.tally.count_error(.invalid);
        next = worker.pacer.finished(current.connection, .failed);
    }
    unreachable;
}

/// Gives the connection's client one request in a free slot. False when the client refuses it.
pub fn hand(worker: anytype, connection: anytype, send: *const plan.Send, preamble: bool) bool {
    const slot = free_slot(connection);
    // Field by field: a literal of the whole slot fills its body in a safe build, 16 KiB a request.
    slot.state = .taken;
    slot.preamble = preamble;
    slot.queued = send.queued;
    slot.planned_ns = send.planned_ns;
    slot.sent_ns = 0;
    slot.request = .{ .method = "GET", .path = worker.options.paths[send.url] };
    // An empty headers buffer drops the response's headers, which the tool does not read.
    slot.response = .{ .body = &slot.body };
    if (send.queued) worker.tally.queue_wait.record(worker.now_ns - send.planned_ns);
    slot.id = connection.client.request(&slot.request, &slot.response) catch {
        slot.state = .free;
        return false;
    };
    connection.dirty = true;
    return true;
}

fn free_slot(connection: anytype) *@TypeOf(connection.slots[0]) {
    for (&connection.slots) |*slot| {
        if (slot.state == .free) return slot;
    }
    // The window counts each connection's requests, so it hands none past the slots.
    unreachable;
}

/// Gives each slot whose send the last tick handed to the kernel that tick's reading as its send
/// instant, and counts its send lateness.
pub fn stamp_sends(worker: anytype) void {
    if (!worker.stamps_due) return;
    worker.stamps_due = false;
    for (worker.memory.connections) |*connection| {
        for (&connection.slots) |*slot| {
            if (slot.state != .submitted) continue;
            slot.state = .sent;
            slot.sent_ns = worker.now_ns;
            if (slot.preamble) continue;
            const lateness_ns = worker.now_ns - slot.planned_ns;
            worker.tally.sent += 1;
            worker.tally.send_lateness.record(lateness_ns);
            if (!slot.queued) worker.tally.send_lateness_not_queued.record(lateness_ns);
            worker.local.count_sent(lateness_ns);
        }
    }
}

/// An exchange ended: colibri calls the connection's handler inside a turn.
pub fn finished(worker: anytype, connection: anytype, ended: client.Finished) void {
    const Slot = @TypeOf(connection.slots[0]);
    const slot: *Slot = @fieldParentPtr("response", ended.response);
    assert(slot.state != .free and ended.request == &slot.request);
    const answered = ended.response.result == .response;
    const state = slot.state;
    slot.state = .free;
    if (slot.preamble) return preamble_ended(worker, answered);
    if (answered) {
        worker.tally.count_status(@intFromEnum(ended.response.status));
        worker.tally.latency.record(worker.now_ns - slot.planned_ns);
        if (state == .sent) worker.tally.from_send.record(worker.now_ns - slot.sent_ns);
        worker.tally.last_end_ns = worker.now_ns;
        worker.local.answered += 1;
    } else worker.tally.count_error(.of(ended.response.result));
    const next = worker.pacer.finished(connection.index, if (answered) .answered else .failed) orelse return;
    dispatch(worker, next);
}

fn preamble_ended(worker: anytype, answered: bool) void {
    assert(worker.phase == .preamble and worker.preamble_left > 0);
    worker.preamble_left -= 1;
    if (answered) return;
    worker.tally.preamble_failed += 1;
    worker.tally.count_error(.preamble_failed);
}

/// Ends each request still in flight, with no event: the drain's end, or the preamble's. Returns
/// how many it ended.
pub fn cancel_all(worker: anytype) u32 {
    var cancelled: u32 = 0;
    for (worker.memory.connections) |*connection| {
        for (&connection.slots) |*slot| {
            if (slot.state == .free) continue;
            connection.client.cancel(slot.id, worker.now_ns);
            slot.state = .free;
            connection.dirty = true;
            cancelled += 1;
        }
    }
    return cancelled;
}
