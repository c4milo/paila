//! The address of a run's server (decision 19). A URL's host is an address, which the program
//! converts, or a name, which it resolves once, at the start: first in the system's hosts file,
//! then through cocuyo's engine, which asks the name servers of the system's `resolv.conf` for
//! the name's IPv4 addresses and then for its IPv6 ones. Each connection goes to the first
//! address. The engine runs on a Rotor loop of the main thread, which ends before the workers
//! start.
const std = @import("std");
const rotor = @import("rotor");
const cocuyo = @import("cocuyo");
const dns = @import("cocuyo_rotor");
const urls = @import("urls");
const worker = @import("worker");
const constants = @import("constants.zig");
const memory = @import("memory.zig");

const net = std.Io.net;

pub const Error = error{ InvalidAddress, UnknownHost, ResolverFailed } || memory.Error;

/// cocuyo's engine for one lookup at a time, over DNS in the clear, with no cache.
const Resolver = dns.Resolver(.{
    .lookups = constants.resolver_lookups,
    .tag = dns.constants.tag_default,
    .group_buffers = dns.constants.group_buffers_default,
    .tcp_connections = dns.constants.tcp_connections_default,
    .tcp_group_buffers = dns.constants.tcp_group_buffers_default,
    .requests = null,
    .tcp_message_bytes = dns.limits.tcp_message_bytes_max,
    .tls = dns.tls.None,
    .quic = dns.quic.None,
    .doh = dns.channel.None,
});
const loop_options: rotor.Loop.Options = .{ .operations = Resolver.loop_operations };

/// The address of `origin`'s host, with port 0, as a colibri client takes it. `seed` comes from
/// the system's entropy: cocuyo draws each query's id and case pattern from it.
pub fn address(io: std.Io, origin: *const urls.Origin, seed: u64) Error!worker.Address {
    switch (origin.host_kind) {
        .ipv4, .ipv6 => {
            const parsed = net.IpAddress.parse(origin.host, 0) catch return error.InvalidAddress;
            return switch (parsed) {
                .ip4 => |ip4| .init(&ip4.bytes, 0),
                .ip6 => |ip6| .init(&ip6.bytes, 0),
            };
        },
        .name => {},
    }
    const hosts_text = whole(io, constants.hosts_path, try memory.slice(u8, constants.hosts_file_bytes_max));
    if (from_hosts(hosts_text, origin.host, try memory.one(cocuyo.hosts.Storage))) |found| return found;
    const conf_text = whole(io, constants.resolv_conf_path, try memory.slice(u8, constants.resolv_conf_bytes_max));
    const config = cocuyo.resolv_conf.parse(conf_text, try memory.one(cocuyo.resolv_conf.Storage));
    return from_servers(&config, origin.host, seed);
}

/// The whole file at `path`, or no bytes when it cannot be read: a system with no hosts file or
/// no `resolv.conf` has the defaults of an empty one.
fn whole(io: std.Io, path: []const u8, buffer: []u8) []const u8 {
    return std.Io.Dir.cwd().readFile(io, path, buffer) catch "";
}

/// The first address that the text of a hosts file gives `name`, or null when it names none.
fn from_hosts(text: []const u8, name: []const u8, storage: *cocuyo.hosts.Storage) ?worker.Address {
    const hosts = cocuyo.hosts.parse(text, storage);
    const wanted = cocuyo.Name.parse(name) catch return null;
    var found: [1]cocuyo.Address = undefined;
    if (hosts.find(&wanted, null, &found) == 0) return null;
    return converted(&found[0]);
}

fn converted(found: *const cocuyo.Address) worker.Address {
    return switch (found.family) {
        .ipv4 => .init(found.octets[0..cocuyo.constants.address_v4_bytes], 0),
        .ipv6 => .init(&found.octets, 0),
    };
}

/// The first address the name servers of `config` give `name`: an IPv4 one, or else an IPv6 one.
/// `resolve_test.zig` calls it with a name server of its own.
pub fn from_servers(config: *const cocuyo.Config, name: []const u8, seed: u64) Error!worker.Address {
    var loop: rotor.Loop = undefined;
    const loop_memory = try memory.aligned(.fromByteUnits(rotor.memory_alignment), rotor.Loop.memory_bytes(&loop_options));
    loop.init(loop_memory, &loop_options) catch return error.ResolverFailed;
    defer loop.deinit();
    const events = try memory.slice(rotor.Event, constants.resolver_events_max);
    // The first tick reads the clock.
    _ = loop.tick(events, 0) catch return error.ResolverFailed;
    const resolver = try memory.one(Resolver);
    resolver.init(&loop, config, null, seed, loop.now_ns()) catch return error.ResolverFailed;
    defer {
        // The engine's receives and its timer end, the loop hands over each final event, and
        // then the sockets close.
        resolver.deinit();
        // A loop that fails here ends with the process: the sockets close with it.
        loop.drain(events) catch {};
        resolver.close();
    }
    for ([_]cocuyo.Kind{ .a, .aaaa }) |kind| {
        const question = cocuyo.Question.parse(name, kind) catch return error.UnknownHost;
        if (try asked(&loop, resolver, &question, events)) |found| return found;
    }
    return error.UnknownHost;
}

/// The first address of a lookup's answer, or null for an answer with none and for a failure,
/// such as a name that does not exist.
fn first_address(outcome: anytype) ?worker.Address {
    return switch (outcome.*) {
        .answer => |answer| if (answer.addresses.len > 0) converted(&answer.addresses[0]) else null,
        .failure => null,
    };
}

/// Asks one question, and returns the first address of its answer, or null when it has none.
fn asked(loop: *rotor.Loop, resolver: *Resolver, question: *const cocuyo.Question, events: []rotor.Event) Error!?worker.Address {
    _ = resolver.start(question, loop.now_ns()) catch return error.ResolverFailed;
    for (0..constants.resolver_ticks_max) |_| {
        resolver.drive(loop.now_ns());
        if (resolver.take(loop.now_ns())) |result| return first_address(&result.outcome);
        const count = loop.tick(events, constants.resolver_tick_ns) catch return error.ResolverFailed;
        for (events[0..count]) |event| _ = resolver.apply(event, loop.now_ns());
    }
    // The engine ends each lookup within its own timeouts, well inside these ticks.
    return error.ResolverFailed;
}

test "decision 19: an address is converted, and the hosts file names a host first" {
    const io = std.testing.io;
    const ipv4 = try address(io, &.{ .scheme = .http, .host = "127.0.0.1", .host_kind = .ipv4, .port = 80, .authority = "127.0.0.1" }, 1);
    try std.testing.expectEqual(4, ipv4.len);
    try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, ipv4.octets[0..4]);
    const ipv6 = try address(io, &.{ .scheme = .http, .host = "::1", .host_kind = .ipv6, .port = 80, .authority = "[::1]" }, 1);
    try std.testing.expectEqual(16, ipv6.len);
    try std.testing.expectEqual(1, ipv6.octets[15]);
    try std.testing.expectError(error.InvalidAddress, address(io, &.{ .scheme = .http, .host = "1:2", .host_kind = .ipv6, .port = 80, .authority = "[1:2]" }, 1));

    const storage = try memory.one(cocuyo.hosts.Storage);
    const text = "# a hosts file\n192.0.2.7 first.test alias.test\n2001:db8::9 six.test\n192.0.2.8 first.test\n";
    const first = from_hosts(text, "first.test", storage).?;
    try std.testing.expectEqualSlices(u8, &.{ 192, 0, 2, 7 }, first.octets[0..first.len]);
    const alias = from_hosts(text, "ALIAS.test", storage).?;
    try std.testing.expectEqualSlices(u8, &.{ 192, 0, 2, 7 }, alias.octets[0..alias.len]);
    const six = from_hosts(text, "six.test", storage).?;
    try std.testing.expectEqual(16, six.len);
    try std.testing.expectEqual(9, six.octets[15]);
    try std.testing.expectEqual(null, from_hosts(text, "absent.test", storage));
    try std.testing.expectEqual(null, from_hosts("", "first.test", storage));
}

test {
    _ = @import("resolve_test.zig");
}
