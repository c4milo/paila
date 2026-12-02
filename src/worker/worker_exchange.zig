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
            .send => |send| {
                worker.tally.row(send.planned_ns).planned += 1;
                dispatch(worker, send);
            },
            .queued => |planned_ns| {
                const row = worker.tally.row(planned_ns);
                row.planned += 1;
                row.queued += 1;
            },
            .refused => |planned_ns| {
                worker.tally.row(planned_ns).planned += 1;
                worker.tally.count_end(planned_ns, .refused);
                worker.tally.count_error_at(planned_ns, .queue_full);
            },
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
        worker.tally.count_end(current.planned_ns, .failed);
        worker.tally.count_error_at(current.planned_ns, .invalid);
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
    slot.connects = connection.connects;
    slot.planned_ns = send.planned_ns;
    slot.sent_ns = 0;
    const options = &worker.options;
    slot.request = .{ .method = options.method, .path = options.paths[send.url], .headers = options.headers, .body = options.body };
    // An empty headers buffer drops the response's headers, which the tool does not read.
    slot.response = .{ .body = &slot.body };
    if (send.queued and !preamble and worker.tally.measured(send.planned_ns)) worker.tally.queue_wait.record(worker.now_ns - send.planned_ns);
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
            if (!slot.preamble) count_send(worker, slot, slot.connects != connection.connects);
        }
    }
}

/// Counts the send of `slot`'s request: its lateness in its row, and in the histograms when the
/// request is past the warm-up (decision 23). A request that waited for its connection to
/// connect again waited for the server, so its lateness is not the tool's own (decision 21).
fn count_send(worker: anytype, slot: anytype, reconnected: bool) void {
    const lateness_ns = worker.now_ns - slot.planned_ns;
    worker.local.count_sent(lateness_ns);
    const row = worker.tally.row(slot.planned_ns);
    row.lateness_max_ns = @max(row.lateness_max_ns, lateness_ns);
    if (!worker.tally.measured(slot.planned_ns)) return;
    worker.tally.sent += 1;
    worker.tally.send_lateness.record(lateness_ns);
    if (slot.queued) return;
    if (reconnected) {
        worker.tally.reconnected += 1;
    } else worker.tally.send_lateness_not_queued.record(lateness_ns);
}

/// An exchange ended: colibri calls the connection's handler inside a turn.
pub fn finished(worker: anytype, connection: anytype, ended: client.Finished) void {
    const Slot = @TypeOf(connection.slots[0]);
    const slot: *Slot = @fieldParentPtr("response", ended.response);
    assert(slot.state != .free and ended.request == &slot.request);
    const answered = ended.response.result == .response;
    const state = slot.state;
    slot.state = .free;
    if (slot.preamble) return preamble_ended(worker, if (answered) null else ErrorKind.of(ended.response.result));
    worker.tally.count_end(slot.planned_ns, if (answered) .answered else .failed);
    if (answered) {
        answered_at(worker, slot, state == .sent, @intFromEnum(ended.response.status));
    } else worker.tally.count_error_at(slot.planned_ns, .of(ended.response.result));
    const next = worker.pacer.finished(connection.index, if (answered) .answered else .failed) orelse return;
    dispatch(worker, next);
}

/// Counts the response of `slot`'s request: its latency in its row, and in the histograms when
/// the request is past the warm-up (decision 23).
fn answered_at(worker: anytype, slot: anytype, sent: bool, status: u32) void {
    const latency_ns = worker.now_ns - slot.planned_ns;
    const row = worker.tally.row(slot.planned_ns);
    row.latency_sum_ns +|= latency_ns;
    row.latency_max_ns = @max(row.latency_max_ns, latency_ns);
    worker.tally.last_end_ns = worker.now_ns;
    worker.local.answered += 1;
    if (!worker.tally.measured(slot.planned_ns)) return;
    worker.tally.count_status(status);
    worker.tally.latency.record(latency_ns);
    if (sent) worker.tally.from_send.record(worker.now_ns - slot.sent_ns);
}

/// Counts the end of a preamble's request: no error, or the cause of its failure.
fn preamble_ended(worker: anytype, failure: ?ErrorKind) void {
    assert(worker.phase == .preamble and worker.preamble_left > 0);
    worker.preamble_left -= 1;
    const kind = failure orelse return;
    worker.tally.preamble_failed += 1;
    worker.tally.preamble_errors[@intFromEnum(kind)] += 1;
    worker.tally.count_error(.preamble_failed);
}

/// Ends each request of the plan whose timeout has passed (decision 26), at most once each
/// scan period. A request counts from its send instant, or from its planned instant while it
/// waits to be sent. It ends `failed`, with the cause `timeout`, and frees its stream.
pub fn expire(worker: anytype) void {
    const timeout_ns = worker.options.timeout_ns orelse return;
    if (worker.now_ns < worker.timeout_scan_ns) return;
    worker.timeout_scan_ns = worker.now_ns + @max(timeout_ns / constants.timeout_scan_divisor, constants.timeout_scan_ns_min);
    for (worker.memory.connections) |*connection| {
        for (&connection.slots) |*slot| {
            if (past_timeout(worker.now_ns, slot, timeout_ns)) expire_one(worker, connection, slot);
        }
    }
}

/// Whether the request of `slot` has had no response for `timeout_ns`: from its send instant,
/// or from its planned instant while it waits to be sent.
fn past_timeout(now_ns: u64, slot: anytype, timeout_ns: u64) bool {
    if (slot.state == .free or slot.preamble) return false;
    const from_ns = if (slot.state == .sent) slot.sent_ns else slot.planned_ns;
    return now_ns -| from_ns >= timeout_ns;
}

fn expire_one(worker: anytype, connection: anytype, slot: anytype) void {
    connection.client.cancel(slot.id, worker.now_ns);
    slot.state = .free;
    connection.dirty = true;
    worker.tally.count_end(slot.planned_ns, .failed);
    worker.tally.count_error_at(slot.planned_ns, .timeout);
    // The stream passes to the oldest request of the queue, as when a response ends.
    const next = worker.pacer.finished(connection.index, .failed) orelse return;
    dispatch(worker, next);
}

/// Ends each request still in flight, with no event: the drain's end, or the preamble's. Returns
/// how many it ended.
pub fn cancel_all(worker: anytype) u32 {
    var cancelled: u32 = 0;
    for (worker.memory.connections) |*connection| {
        for (&connection.slots) |*slot| {
            if (slot.state == .free) continue;
            connection.client.cancel(slot.id, worker.now_ns);
            // A request of the plan that the drain's end cancels is unanswered (decision 10).
            if (!slot.preamble and worker.phase == .drain) worker.tally.count_end(slot.planned_ns, .unanswered);
            slot.state = .free;
            connection.dirty = true;
            cancelled += 1;
        }
    }
    return cancelled;
}
