//! The test of `resolve.zig`'s lookups through cocuyo's engine: a name server on the loopback
//! that answers one name with an address and each other name with NXDOMAIN (RFC 1035 §4.1).
const std = @import("std");
const builtin = @import("builtin");
const cocuyo = @import("cocuyo");
const memory = @import("memory.zig");
const resolve = @import("resolve.zig");

const linux = std.os.linux;

/// The bytes of a DNS header, and the offsets of its flags and counts (RFC 1035 §4.1.1).
const header_len = 12;

/// Writes the response to `query` into `out`, and returns its length: the header, the question
/// as the query spells it, and for the name `answered.test` asked for an A record, one address.
fn respond(query: []const u8, out: []u8) usize {
    var end: usize = header_len;
    while (query[end] != 0) end += query[end] + 1;
    const kind = query[end + 2];
    end += 5;
    @memcpy(out[0..end], query[0..end]);
    const found = kind == 1 and query[header_len] == 8 and std.ascii.eqlIgnoreCase(query[header_len + 1 ..][0..8], "answered");
    // QR, RD and RA, and the response code: 0, or 3 for a name that does not exist.
    out[2] = 0x81;
    out[3] = if (found) 0x80 else 0x83;
    // One question, one answer or none, and no other record.
    @memcpy(out[4..12], &[_]u8{ 0, 1, 0, @intFromBool(found), 0, 0, 0, 0 });
    if (!found) return end;
    // The name at offset 12, type A, class IN, a TTL of 60 s, and 4 bytes: 192.0.2.55.
    const record = [_]u8{ 0xC0, 0x0C, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 192, 0, 2, 55 };
    @memcpy(out[end..][0..record.len], &record);
    return end + record.len;
}

/// Answers each query on `socket` until the test closes it.
fn serve(socket: i32) void {
    var query: [512]u8 = undefined;
    var response: [512]u8 = undefined;
    for (0..64) |_| {
        var from: linux.sockaddr.in = undefined;
        var from_len: linux.socklen_t = @sizeOf(linux.sockaddr.in);
        const received: isize = @bitCast(linux.recvfrom(socket, &query, query.len, 0, @ptrCast(&from), &from_len));
        if (received < header_len + 5) return;
        const len = respond(query[0..@intCast(received)], &response);
        _ = linux.sendto(socket, &response, len, 0, @ptrCast(&from), from_len);
    }
}

test "decision 19: a name server's answer gives the address, and a name it does not know is unknown" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const socket: i32 = @intCast(linux.socket(linux.AF.INET, linux.SOCK.DGRAM, 0));
    var bound: linux.sockaddr.in = .{ .port = 0, .addr = std.mem.nativeToBig(u32, 0x7F000001) };
    try std.testing.expectEqual(0, linux.bind(socket, @ptrCast(&bound), @sizeOf(linux.sockaddr.in)));
    var bound_len: linux.socklen_t = @sizeOf(linux.sockaddr.in);
    try std.testing.expectEqual(0, linux.getsockname(socket, @ptrCast(&bound), &bound_len));
    const thread = try std.Thread.spawn(.{}, serve, .{socket});

    const storage = try memory.one(cocuyo.resolv_conf.Storage);
    var config = cocuyo.resolv_conf.parse("options timeout:1 attempts:1\n", storage);
    const servers = [_]cocuyo.Server{.{ .endpoint = .{ .address = .from_v4(.{ 127, 0, 0, 1 }), .port = std.mem.bigToNative(u16, bound.port) } }};
    config.servers = &servers;

    const found = try resolve.from_servers(&config, "answered.test", 7);
    try std.testing.expectEqualSlices(u8, &.{ 192, 0, 2, 55 }, found.octets[0..found.len]);
    try std.testing.expectError(error.UnknownHost, resolve.from_servers(&config, "absent.test", 7));

    // A datagram shorter than a query ends the server's thread.
    _ = linux.sendto(socket, "end", 3, 0, @ptrCast(&bound), bound_len);
    thread.join();
    _ = linux.close(socket);
}
