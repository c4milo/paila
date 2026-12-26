//! The TLS value of a run over `https` (docs/design.md §10, decision 9): how each connection's
//! client judges the server. The main thread makes one, and each client copies it. The anchors,
//! the pins and the server's name stay in the main thread's memory while the run lasts.
const std = @import("std");
const colibri = @import("colibri");
const stdx = @import("stdx");

const tls = colibri.tls;

/// What a client's pool takes as `tls`.
pub const Tls = tls.Client;
/// A root that a run trusts, and the SHA-256 of a key's SubjectPublicKeyInfo.
pub const Anchor = tls.Anchor;
pub const Pin = tls.Pin;
/// The anchors one TLS value holds at most.
pub const anchors_max = tls.constants.limits.anchors_max;

pub const Error = error{BundleInvalid};

/// Reads the CERTIFICATE blocks of a CA bundle in PEM into `der` and `storage`, and returns the
/// anchors. A DER buffer of three quarters of the bundle's length holds its DER. A bundle with no
/// certificate, with a block of another label, or with more than `storage` holds is refused.
pub fn anchors(bundle: []const u8, der: []u8, storage: []Anchor) Error![]const Anchor {
    return tls.pem.anchors(bundle, der, storage) catch error.BundleInvalid;
}

/// The value of a run that judges the server's chain: it must reach one of `trusted`, be valid
/// at the run's clock, and name `server_name`. With `pins`, the path must also carry one of them.
/// The run resumes no session, so it keeps no ticket.
pub fn web_pki(crypto: stdx.crypto.Context, trusted: []const Anchor, server_name: []const u8, pins: []const Pin) Tls {
    std.debug.assert(trusted.len > 0 and server_name.len > 0);
    return .{
        .trust = .{ .web_pki = .{ .anchors = trusted, .server_name = server_name, .pins = pins } },
        .crypto = crypto,
        .takes_tickets = false,
    };
}

/// The value of a run under `--pin-only`: the server must hold a key that one of `pins` names,
/// and no chain, date or name is judged. `server_name` is sent when the host is a name.
pub fn pinned(crypto: stdx.crypto.Context, pins: []const Pin, server_name: ?[]const u8) Tls {
    std.debug.assert(pins.len > 0);
    return .{
        .trust = .{ .pins = .{ .pins = pins, .server_name = server_name } },
        .crypto = crypto,
        .takes_tickets = false,
    };
}
