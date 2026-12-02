//! The UDP part of a worker's Rotor adapter, for h3 (docs/design.md §7). Each connection's client
//! has a UDP socket of its own, which the worker opens before the client starts (colibri decision
//! 159). One group of receive buffers serves each socket of the worker's loop. A client's one
//! `receive_datagram` stays in flight: Rotor ends a multishot receive now and then, and this file
//! submits it again, so the client sees one receive that goes on. Each function takes the worker
//! (`worker.zig`).
//!
//! The adapter does what colibri's own client does on a UDP socket (decision 20). It reads and
//! sets each datagram's ECN codepoint (RFC 9000 §13.4). On Linux the kernel coalesces the
//! datagrams that one peer sent together into one receive (UDP_GRO), and cuts one send into
//! datagrams of one length (UDP_SEGMENT).
const std = @import("std");
const builtin = @import("builtin");
const assert = std.debug.assert;
const rotor = @import("rotor");
const colibri = @import("colibri");
const constants = @import("constants.zig");
const adapter = @import("worker_adapter.zig");
const cycle = @import("worker_cycle.zig");

const server = colibri.server;

const group_options: rotor.datagram.GroupOptions = .{};
/// The bytes of one receive buffer: the loop's prefix and `datagram_buffer_bytes`, a multiple
/// of 8.
pub const buffer_bytes: u32 = std.mem.alignForward(u32, rotor.datagram.prefix_bytes(group_options) + constants.datagram_buffer_bytes, @alignOf(u64));
/// The bytes and the alignment of the group's memory, which the main thread maps.
pub const group_bytes = rotor.buffers.group_bytes(constants.datagram_buffers, buffer_bytes);
pub const group_alignment = rotor.buffers.group_alignment;

/// Whether the kernel coalesces what a socket receives, and cuts what it sends into segments:
/// Linux alone.
const batches = builtin.os.tag == .linux;

/// Each socket reports each datagram's codepoint, and on Linux the kernel coalesces what arrives.
const socket_options: rotor.sync.DatagramOptions = .{ .control = true, .coalesce = batches };

/// What the adapter does on a client's UDP socket, which the client's configuration names: a
/// send of equal segments in one call on Linux, and each datagram's ECN codepoint both ways.
pub const features: Features = .{ .segments = batches, .ecn = true };
/// The two features a host names for a UDP socket. colibri's root gives their struct no name.
pub const Features = struct { segments: bool, ecn: bool };

comptime {
    // Rotor turns the coalescing off for a socket whose buffers hold less than the longest
    // coalesced receive (Rotor's decision 15).
    if (batches) assert(constants.datagram_buffer_bytes >= rotor.constants.coalesced_bytes_max);
}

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

/// Submits one `send_datagram`, with a record of where it goes and how.
pub fn send(worker: anytype, connection: anytype, id: colibri.OperationId, named: anytype) void {
    // The client asks for segments only of a host whose features name them.
    assert(features.segments or named.segment_bytes == 0);
    const descriptor = connection.descriptors[@intFromEnum(named.socket)].?;
    const record = free_send(connection);
    record.* = .{ .id = id, .to = outbound(named.to, named.ecn, named.segment_bytes) };
    adapter.submit_one(worker, connection, .send_datagram, named.socket, id, .send_to(0, descriptor, named.bytes, &record.to));
    cycle.send_submitted(worker, connection);
}

/// Where a send goes, with the codepoint the client named (RFC 9000 §13.4.1). With
/// `segment_bytes` above 0 the kernel cuts the send into datagrams of that length.
fn outbound(to: server.Address, ecn: server.Ecn, segment_bytes: u16) rotor.datagram.Outbound {
    const codepoint = sent_ecn(ecn);
    return .{
        .peer = rotor_address(to),
        .local = undefined,
        .segment_bytes = segment_bytes,
        .ecn = codepoint,
        .flags = .{ .peer = true, .ecn = codepoint != .not_ect },
    };
}

/// Rotor's name for a codepoint of colibri's (RFC 3168 §5).
fn sent_ecn(ecn: server.Ecn) rotor.datagram.Ecn {
    return switch (ecn) {
        .not_ect => .not_ect,
        .ect_0 => .ect0,
        .ect_1 => .ect1,
        .ecn_ce => .ce,
    };
}

/// The codepoint a datagram arrived with, or Not-ECT when the kernel reported none.
fn received_ecn(from: *const rotor.datagram.Received) server.Ecn {
    if (!from.flags.ecn) return .not_ect;
    return switch (from.ecn) {
        .not_ect => .not_ect,
        .ect0 => .ect_0,
        .ect1 => .ect_1,
        .ce => .ecn_ce,
    };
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
                .result = .{ .datagram = .{ .bytes = delivery.bytes, .from = colibri_address(delivery.from.peer), .ecn = received_ecn(&delivery.from) } },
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
    try std.testing.expect(buffer_bytes % @alignOf(u64) == 0 and buffer_bytes >= constants.datagram_buffer_bytes);
}

test "decision 20: a send carries the client's codepoint and its segment length" {
    const to: server.Address = .init(&.{ 127, 0, 0, 1 }, 8443);
    const plain = outbound(to, .not_ect, 0);
    try std.testing.expectEqual(rotor.datagram.Ecn.not_ect, plain.ecn);
    // Rotor sets no codepoint for a send whose flag is clear.
    try std.testing.expect(plain.flags.peer and !plain.flags.ecn);
    try std.testing.expectEqual(0, plain.segment_bytes);
    try std.testing.expectEqual(8443, plain.peer.port);
    const marked = outbound(to, .ect_0, segment_len);
    try std.testing.expectEqual(rotor.datagram.Ecn.ect0, marked.ecn);
    try std.testing.expect(marked.flags.ecn);
    try std.testing.expectEqual(segment_len, marked.segment_bytes);
}
/// The length of a QUIC datagram that fills its path's least size (RFC 9000 §14). Test-only.
const segment_len: u16 = 1_200;

test "decision 20: each codepoint keeps its meaning both ways" {
    // RFC 3168 §5: Not-ECT is 00, ECT(1) is 01, ECT(0) is 10 and CE is 11.
    const pairs = [_]struct { server.Ecn, rotor.datagram.Ecn }{ .{ .not_ect, .not_ect }, .{ .ect_0, .ect0 }, .{ .ect_1, .ect1 }, .{ .ecn_ce, .ce } };
    for (pairs) |pair| {
        try std.testing.expectEqual(pair[1], sent_ecn(pair[0]));
        var from: rotor.datagram.Received = .{ .peer = rotor_address(.init(&.{ 127, 0, 0, 1 }, 1)), .local = undefined, .segment_bytes = 0, .ecn = pair[1], .flags = .{ .ecn = true } };
        try std.testing.expectEqual(pair[0], received_ecn(&from));
        // A datagram whose codepoint the kernel did not report counts as Not-ECT.
        from.flags.ecn = false;
        try std.testing.expectEqual(server.Ecn.not_ect, received_ecn(&from));
    }
}

test "decision 20: the adapter names both features, and its buffers hold a coalesced receive" {
    try std.testing.expect(features.ecn);
    try std.testing.expectEqual(builtin.os.tag == .linux, features.segments);
    try std.testing.expectEqual(builtin.os.tag == .linux, socket_options.coalesce);
    const payload = buffer_bytes - rotor.datagram.prefix_bytes(group_options);
    if (builtin.os.tag == .linux) try std.testing.expect(payload >= rotor.constants.coalesced_bytes_max);
}
