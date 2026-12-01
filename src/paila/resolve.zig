//! The address of a run's server (decision 9). A URL's host is an address, which the program
//! converts, or a name, which it resolves once, at the start, with the system's resolver. Each
//! connection goes to the first address.
const std = @import("std");
const urls = @import("urls");
const worker = @import("worker");
const constants = @import("constants.zig");

const net = std.Io.net;

pub const Error = error{ InvalidAddress, UnknownHost };

/// The address of `origin`'s host, with port 0, as a colibri client takes it.
pub fn address(io: std.Io, origin: *const urls.Origin) Error!worker.Address {
    return switch (origin.host_kind) {
        .ipv4, .ipv6 => converted(net.IpAddress.parse(origin.host, 0) catch return error.InvalidAddress),
        .name => lookup(io, origin.host),
    };
}

fn converted(parsed: net.IpAddress) worker.Address {
    return switch (parsed) {
        .ip4 => |ip4| .init(&ip4.bytes, 0),
        .ip6 => |ip6| .init(&ip6.bytes, 0),
    };
}

/// The first address the system's resolver gives for `name`.
fn lookup(io: std.Io, name: []const u8) Error!worker.Address {
    const host = net.HostName.init(name) catch return error.UnknownHost;
    var results: [constants.lookup_addresses_max]net.HostName.LookupResult = undefined;
    var queue: std.Io.Queue(net.HostName.LookupResult) = .init(&results);
    host.lookup(io, &queue, .{ .port = 0 }) catch return error.UnknownHost;
    for (0..constants.lookup_addresses_max + 1) |_| {
        const result = queue.getOneUncancelable(io) catch return error.UnknownHost;
        switch (result) {
            .address => |found| return converted(found),
            .canonical_name => {},
        }
    }
    return error.UnknownHost;
}

test "decision 9: an address is converted, and a name is resolved once" {
    const io = std.testing.io;
    const ipv4 = try address(io, &.{ .scheme = .http, .host = "127.0.0.1", .host_kind = .ipv4, .port = 80, .authority = "127.0.0.1" });
    try std.testing.expectEqual(4, ipv4.len);
    try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, ipv4.octets[0..4]);
    const ipv6 = try address(io, &.{ .scheme = .http, .host = "::1", .host_kind = .ipv6, .port = 80, .authority = "[::1]" });
    try std.testing.expectEqual(16, ipv6.len);
    try std.testing.expectEqual(1, ipv6.octets[15]);
    try std.testing.expectError(error.InvalidAddress, address(io, &.{ .scheme = .http, .host = "1:2", .host_kind = .ipv6, .port = 80, .authority = "[1:2]" }));
    const named = try address(io, &.{ .scheme = .http, .host = "localhost", .host_kind = .name, .port = 80, .authority = "localhost" });
    try std.testing.expect(named.len == 4 or named.len == 16);
}
