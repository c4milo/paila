//! The Rotor adapter of a worker's hosted colibri clients (colibri decision 159). A client writes
//! the operations it needs, and this file does each one on the worker's loop and gives back each
//! completion.
//!
//! The adapter puts its tag in the high 32 bits of each `user_data`: the connection, the kind of
//! the operation and the socket. The low 32 bits are colibri's `OperationId`. So each event of a
//! tick goes to its connection by that tag.
const std = @import("std");
const assert = std.debug.assert;
const rotor = @import("rotor");
const colibri = @import("colibri");
const constants = @import("constants.zig");
const cycle = @import("worker_cycle.zig");
const datagram = @import("worker_datagram.zig");

const server = colibri.server;
const Kind = std.meta.Tag(colibri.Operation.Kind);

/// The adapter's tag: the socket of the client, the kind of the operation, and the worker's
/// connection.
pub const Tag = packed struct(u32) { socket: u8, kind: u8, connection: u16 };

/// One operation in flight on a socket, which a cancel can name.
pub const Held = struct {
    id: ?colibri.OperationId = null,
    handle: rotor.Handle = rotor.Handle.none,
};

/// The kinds of operation a socket may have in flight and a cancel may name, in the order a
/// socket keeps them. A send of a datagram is not among them: it ends at once.
const HeldKind = enum { connect, receive, send, shutdown_send, close, receive_datagram };

/// Where a socket keeps the operation of each kind: one of `constants.socket_operations_max`.
pub fn held_index(kind: Kind) usize {
    const held: HeldKind = switch (kind) {
        .connect => .connect,
        .receive => .receive,
        .send => .send,
        .shutdown_send => .shutdown_send,
        .close => .close,
        .receive_datagram => .receive_datagram,
        .accept, .cancel, .send_datagram => unreachable,
    };
    return @intFromEnum(held);
}

comptime {
    assert(@typeInfo(HeldKind).@"enum".fields.len == constants.socket_operations_max);
}

fn user_data(connection: u16, kind: Kind, socket: u8, id: colibri.OperationId) u64 {
    const tag: Tag = .{ .socket = socket, .kind = @intFromEnum(kind), .connection = connection };
    return @as(u64, @as(u32, @bitCast(tag))) << @bitSizeOf(u32) | @intFromEnum(id);
}

/// Does one operation that `connection`'s client wrote in its turn.
pub fn submit(worker: anytype, connection: anytype, operation: *const colibri.Operation) void {
    const id = operation.id;
    switch (operation.kind) {
        .connect => |named| connect(worker, connection, id, named.socket, named.address),
        .receive => |named| {
            const descriptor = connection.descriptors[@intFromEnum(named.socket)].?;
            submit_one(worker, connection, .receive, named.socket, id, rotor.Operation.receive(0, descriptor, named.buffer));
        },
        .send => |named| {
            const descriptor = connection.descriptors[@intFromEnum(named.socket)].?;
            submit_one(worker, connection, .send, named.socket, id, rotor.Operation.send(0, descriptor, named.bytes));
            cycle.send_submitted(worker, connection);
        },
        .shutdown_send => |named| {
            const descriptor = connection.descriptors[@intFromEnum(named.socket)].?;
            submit_one(worker, connection, .shutdown_send, named.socket, id, rotor.Operation.shutdown(0, descriptor, .send));
        },
        .close => |named| close(worker, connection, id, named.socket),
        .cancel => |named| cancel(worker, connection, named.target),
        .receive_datagram => |named| if (comptime @TypeOf(worker.*).speaks_quic) datagram.receive(worker, connection, id, named.socket) else unreachable,
        .send_datagram => |named| if (comptime @TypeOf(worker.*).speaks_quic) datagram.send(worker, connection, id, named) else unreachable,
        // A worker serves no connection.
        .accept => unreachable,
    }
}

/// Submits one operation with its tag, and keeps its handle for a cancel.
pub fn submit_one(worker: anytype, connection: anytype, kind: Kind, socket: colibri.SocketId, id: colibri.OperationId, operation: rotor.Operation) void {
    const index: u8 = @intCast(@intFromEnum(socket));
    var tagged = operation;
    tagged.user_data = user_data(connection.index, kind, index, id);
    var handles: [1]rotor.Handle = undefined;
    // The loop holds each operation of each client, so it takes each one (`loop_options`).
    const taken = worker.loop.submit(&.{tagged}, &handles);
    assert(taken == 1);
    if (kind != .send_datagram) connection.held[index][held_index(kind)] = .{ .id = id, .handle = handles[0] };
    worker.submitted = true;
}

/// Opens a TCP socket of the address's family, sets TCP_NODELAY, and connects it.
fn connect(worker: anytype, connection: anytype, id: colibri.OperationId, socket: colibri.SocketId, address: server.Address) void {
    const index = @intFromEnum(socket);
    connection.connected = false;
    connection.addresses[index] = if (address.len == ipv4_len)
        rotor.Address.ipv4(address.octets[0..ipv4_len].*, address.port)
    else
        rotor.Address.ipv6(address.octets, address.port, address.scope_id);
    const opened = rotor.sync.open_socket(connection.addresses[index].family) catch {
        return complete_now(worker, connection, id, .{ .failed = .family_unsupported });
    };
    rotor.sync.set_no_delay(opened, true) catch {};
    connection.descriptors[index] = opened;
    submit_one(worker, connection, .connect, socket, id, rotor.Operation.connect(0, opened, &connection.addresses[index]));
}

/// The bytes of an IPv4 address in a `server.Address`.
const ipv4_len = 4;

fn close(worker: anytype, connection: anytype, id: colibri.OperationId, socket: colibri.SocketId) void {
    // A connect whose socket the system refused opened nothing, so its close has nothing to
    // close.
    const descriptor = connection.descriptors[@intFromEnum(socket)] orelse {
        return complete_now(worker, connection, id, .closed);
    };
    submit_one(worker, connection, .close, socket, id, rotor.Operation.close(0, descriptor));
}

/// Asks the loop for the final event of the operation `target` names. A target that ended names
/// nothing.
fn cancel(worker: anytype, connection: anytype, target: colibri.OperationId) void {
    for (&connection.held) |*socket| {
        for (socket) |*held| {
            if (held.id != target) continue;
            worker.loop.cancel(held.handle);
            worker.submitted = true;
        }
    }
}

/// Gives the client a completion with no event: the operation ended before it reached the loop.
fn complete_now(worker: anytype, connection: anytype, id: colibri.OperationId, result: colibri.Completion.Result) void {
    connection.client.complete(&.{ .id = id, .result = result }, worker.now_ns);
    connection.dirty = true;
}

/// Gives the event's completion to its connection's client.
pub fn complete(worker: anytype, event: rotor.Event) void {
    const tag: Tag = @bitCast(@as(u32, @truncate(event.user_data >> @bitSizeOf(u32))));
    const id: colibri.OperationId = @enumFromInt(@as(u32, @truncate(event.user_data)));
    const kind: Kind = @enumFromInt(tag.kind);
    const connection = &worker.memory.connections[tag.connection];
    if (comptime @TypeOf(worker.*).speaks_quic) {
        if (kind == .receive_datagram) return datagram.received(worker, connection, tag.socket, id, event);
        if (kind == .send_datagram) return datagram.sent(worker, connection, id, event);
    }
    // Each other operation ends with one event, so the socket holds it no longer.
    assert(!event.flags.more);
    connection.held[tag.socket][held_index(kind)] = .{};
    const result: colibri.Completion.Result = if (event.outcome()) |count|
        succeeded(connection, tag.socket, kind, count)
    else |failure|
        failed(connection, tag.socket, kind, failure);
    connection.client.complete(&.{ .id = id, .result = result }, worker.now_ns);
    connection.dirty = true;
}

fn succeeded(connection: anytype, socket: u8, kind: Kind, count: u32) colibri.Completion.Result {
    switch (kind) {
        .connect => return .connected,
        .receive => return .{ .received = count },
        .send => return .{ .sent = count },
        .shutdown_send => return .shut_down,
        .close => {
            connection.descriptors[socket] = null;
            return .closed;
        },
        // The datagram operations end in `worker_datagram.zig`.
        .accept, .cancel, .receive_datagram, .send_datagram => unreachable,
    }
}

/// The result of an operation that failed. A close that failed and was not canceled frees its
/// descriptor all the same, so the socket is closed.
fn failed(connection: anytype, socket: u8, kind: Kind, failure: rotor.Error) colibri.Completion.Result {
    const canceled = failure == error.Canceled or failure == error.Timeout;
    if (kind == .close and !canceled) connection.descriptors[socket] = null;
    return failure_result(failure);
}

/// colibri's result for one of Rotor's errors. A cancel and a deadline that passed are both
/// `.canceled`.
pub fn failure_result(failure: rotor.Error) colibri.Completion.Result {
    return switch (failure) {
        error.Canceled, error.Timeout => .canceled,
        error.ConnectionRefused => .{ .failed = .refused },
        error.ConnectionReset, error.ConnectionAborted, error.BrokenPipe => .{ .failed = .reset },
        error.NetworkUnreachable => .{ .failed = .unreachable_address },
        else => .{ .failed = .other },
    };
}

test "the tag and the operation's id fill the two halves of user_data" {
    const id: colibri.OperationId = @enumFromInt(0xA1B2C3D4);
    const data = user_data(0x0123, .send, 0x45, id);
    const tag: Tag = @bitCast(@as(u32, @truncate(data >> @bitSizeOf(u32))));
    try std.testing.expectEqual(0x0123, tag.connection);
    try std.testing.expectEqual(0x45, tag.socket);
    try std.testing.expectEqual(@intFromEnum(Kind.send), tag.kind);
    try std.testing.expectEqual(0xA1B2C3D4, @as(u32, @truncate(data)));
    // Each kind a socket holds has a place of its own.
    const kinds = [_]Kind{ .connect, .receive, .send, .shutdown_send, .close, .receive_datagram };
    for (kinds, 0..) |kind, index| try std.testing.expectEqual(index, held_index(kind));
    try std.testing.expectEqual(constants.socket_operations_max, kinds.len);
}
