//! The UDP part of a worker's Rotor adapter, for h3 (docs/design.md §7). Each connection's client
//! has a UDP socket of its own, which the worker opens before the client starts (colibri decision
//! 159). One group of receive buffers serves each socket of the worker's loop. A client's one
//! `receive_datagram` stays in flight: Rotor ends a multishot receive now and then, and this file
//! submits it again, so the client sees one receive that goes on. Each function takes the worker
//! (`worker.zig`).
const std = @import("std");
const assert = std.debug.assert;
const rotor = @import("rotor");
const colibri = @import("colibri");
const constants = @import("constants.zig");
const adapter = @import("worker_adapter.zig");
const cycle = @import("worker_cycle.zig");

const server = colibri.server;

const group_options: rotor.datagram.GroupOptions = .{};
/// The bytes of one receive buffer: the loop's prefix and one datagram, a multiple of 8.
pub const buffer_bytes: u32 = std.mem.alignForward(u32, rotor.datagram.prefix_bytes(group_options) + constants.datagram_bytes_max, @alignOf(u64));
/// The bytes and the alignment of the group's memory, which the main thread maps.
pub const group_bytes = rotor.buffers.group_bytes(constants.datagram_buffers, buffer_bytes);
pub const group_alignment = rotor.buffers.group_alignment;

/// A buffer holds one datagram, so the kernel coalesces none. The client's configuration names
/// the adapter's features: one datagram a send, and no ECN codepoint.
const socket_options: rotor.sync.DatagramOptions = .{ .coalesce = false };

/// One send in flight on a connection's UDP socket: where it goes, which Rotor reads until the
/// send's event, and the client's operation.
pub const Send = struct {
    id: ?colibri.OperationId = null,
    to: rotor.datagram.Outbound = undefined,
};

/// Gives the loop the group of receive buffers. The worker's thread calls it once, after it
/// starts its loop.
pub fn start(worker: anytype) !void {
    worker.datagram_group = try worker.loop.reserve_buffer_group();
    try worker.loop.provide_datagram_buffers(worker.datagram_group, worker.memory.datagrams, constants.datagram_buffers, buffer_bytes, group_options);
}

/// Opens the UDP socket of `connection`, bound to a port that the system chooses, of the family
/// of the server's address. Returns false when the system refuses it.
pub fn open(worker: anytype, connection: anytype) bool {
    const Client = @TypeOf(connection.client);
    const ipv4 = worker.options.address.len == ipv4_len;
    const any: rotor.Address = if (ipv4) .ipv4(@splat(0), 0) else .ipv6(@splat(0), 0, 0);
    const opened = rotor.sync.open_datagram(any.family, &any, socket_options) catch return false;
    connection.descriptors[@intFromEnum(if (ipv4) Client.datagram_ipv4 else Client.datagram_ipv6)] = opened;
    connection.sends = @splat(.{});
    return true;
}

/// Closes the UDP socket of `connection`, once its client has stopped.
pub fn close(connection: anytype) void {
    const Client = @TypeOf(connection.client);
    for ([_]colibri.SocketId{ Client.datagram_ipv4, Client.datagram_ipv6 }) |socket| {
        const descriptor = connection.descriptors[@intFromEnum(socket)] orelse continue;
        rotor.sync.close_now(descriptor);
        connection.descriptors[@intFromEnum(socket)] = null;
    }
}

/// Submits the multishot receive of a client's `receive_datagram`.
pub fn receive(worker: anytype, connection: anytype, id: colibri.OperationId, socket: colibri.SocketId) void {
    const descriptor = connection.descriptors[@intFromEnum(socket)].?;
    const operation: rotor.Operation = .receive_from(0, descriptor, worker.datagram_group);
    adapter.submit_one(worker, connection, .receive_datagram, socket, id, operation);
}

/// Submits one `send_datagram`, with a record of where it goes.
pub fn send(worker: anytype, connection: anytype, id: colibri.OperationId, named: anytype) void {
    // The adapter's features ask for one datagram a send, with no codepoint.
    assert(named.segment_bytes == 0);
    const descriptor = connection.descriptors[@intFromEnum(named.socket)].?;
    const record = free_send(connection);
    record.* = .{ .id = id, .to = .{
        .peer = rotor_address(named.to),
        .local = undefined,
        .segment_bytes = 0,
        .ecn = .not_ect,
        .flags = .{ .peer = true },
    } };
    adapter.submit_one(worker, connection, .send_datagram, named.socket, id, .send_to(0, descriptor, named.bytes, &record.to));
    cycle.send_submitted(worker, connection);
}

fn free_send(connection: anytype) *Send {
    for (&connection.sends) |*record| {
        if (record.id == null) return record;
    }
    // A client holds no more sends in flight than its operations, which size `sends`.
    unreachable;
}

/// What the adapter does with one event of a client's receive.
pub const Step = enum {
    /// The event holds a datagram, and Rotor's receive goes on.
    deliver,
    /// The event holds a datagram, and Rotor's receive ended with it: the adapter submits the
    /// receive again, so the client's goes on.
    deliver_and_submit,
    /// The event holds no datagram, since each buffer was in use: the adapter submits the receive
    /// again, and the client sees nothing.
    submit,
    /// A cancel or a failure: the client's receive ends.
    end,
};

/// The step for an event with or without a buffer, with or without `more`, and with `failure`
/// when it holds no datagram.
pub fn step_of(buffer: bool, more: bool, failure: ?rotor.Error) Step {
    if (buffer) return if (more) .deliver else .deliver_and_submit;
    // An event with no datagram is the last of Rotor's receive.
    assert(!more and failure != null);
    return if (failure.? == error.BuffersExhausted) .submit else .end;
}

/// Gives the client the datagram of a receive's event, and keeps the receive in flight. A
/// datagram cut short is dropped, as a lost one is.
pub fn received(worker: anytype, connection: anytype, socket: u8, id: colibri.OperationId, event: rotor.Event) void {
    const failure: ?rotor.Error = if (event.flags.buffer) null else if (event.outcome()) |_| error.Unexpected else |failure| failure;
    const step = step_of(event.flags.buffer, event.flags.more, failure);
    if (step == .deliver or step == .deliver_and_submit) {
        const delivery = worker.loop.datagram(worker.datagram_group, event);
        assert(delivery.from.segment_bytes == 0);
        if (!delivery.from.flags.truncated) {
            connection.client.complete(&.{
                .id = id,
                .more = true,
                .result = .{ .datagram = .{ .bytes = delivery.bytes, .from = colibri_address(delivery.from.peer) } },
            }, worker.now_ns);
            connection.dirty = true;
        }
        worker.loop.give_back_buffer(worker.datagram_group, event.flags.buffer_id);
    }
    switch (step) {
        .deliver => {},
        .deliver_and_submit, .submit => receive(worker, connection, id, @enumFromInt(socket)),
        .end => {
            connection.held[socket][adapter.held_index(.receive_datagram)] = .{};
            connection.client.complete(&.{ .id = id, .result = adapter.failure_result(failure.?) }, worker.now_ns);
            connection.dirty = true;
        },
    }
}

/// Gives the client the end of one send, and frees its record.
pub fn sent(worker: anytype, connection: anytype, id: colibri.OperationId, event: rotor.Event) void {
    for (&connection.sends) |*record| {
        if (record.id != id) continue;
        record.id = null;
        const result: colibri.Completion.Result = if (event.outcome()) |count| .{ .datagram_sent = count } else |failure| adapter.failure_result(failure);
        connection.client.complete(&.{ .id = id, .result = result }, worker.now_ns);
        connection.dirty = true;
        return;
    }
    unreachable;
}

/// The bytes of an IPv4 address in a `server.Address`.
const ipv4_len = rotor.Address.ipv4_bytes;

fn rotor_address(address: server.Address) rotor.Address {
    if (address.len == ipv4_len) return .ipv4(address.octets[0..ipv4_len].*, address.port);
    return .ipv6(address.octets, address.port, address.scope_id);
}

fn colibri_address(address: rotor.Address) server.Address {
    var converted: server.Address = switch (address.family) {
        .ipv4 => .init(address.bytes[0..ipv4_len], address.port),
        .ipv6 => .init(&address.bytes, address.port),
    };
    converted.scope_id = address.scope_id;
    return converted;
}

test "a client's receive goes on when Rotor's ends with a datagram or for want of a buffer" {
    try std.testing.expectEqual(Step.deliver, step_of(true, true, null));
    try std.testing.expectEqual(Step.deliver_and_submit, step_of(true, false, null));
    try std.testing.expectEqual(Step.submit, step_of(false, false, error.BuffersExhausted));
    try std.testing.expectEqual(Step.end, step_of(false, false, error.Canceled));
    try std.testing.expectEqual(Step.end, step_of(false, false, error.ConnectionRefused));
}

test "an address keeps its bytes, its port and its scope both ways" {
    const ipv4: server.Address = .init(&.{ 127, 0, 0, 1 }, 8443);
    const there = rotor_address(ipv4);
    try std.testing.expectEqual(rotor.Address.Family.ipv4, there.family);
    try std.testing.expectEqual(8443, there.port);
    const back = colibri_address(there);
    try std.testing.expectEqual(ipv4.len, back.len);
    try std.testing.expectEqual(8443, back.port);
    try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, back.octets[0..ipv4_len]);
    var ipv6: server.Address = .init(&([_]u8{0} ** 15 ++ [_]u8{1}), 443);
    ipv6.scope_id = 7;
    const round = colibri_address(rotor_address(ipv6));
    try std.testing.expectEqual(16, round.len);
    try std.testing.expectEqual(7, round.scope_id);
    try std.testing.expectEqual(1, round.octets[15]);
    try std.testing.expect(buffer_bytes % @alignOf(u64) == 0 and buffer_bytes >= constants.datagram_bytes_max);
}
