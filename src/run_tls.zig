//! The TLS value of a run (docs/design.md §10, decision 9): none for `http`. For `https`, the
//! pins alone under `--pin-only`, and else the anchors of `--cacert` or of the system's trust
//! store, with the pins if any.
const std = @import("std");
const stdx = @import("stdx");
const arguments = @import("arguments");
const urls = @import("urls");
const worker = @import("worker");
const constants = @import("constants.zig");
const memory = @import("memory.zig");
const trust_store = @import("trust_store.zig");

const trust = worker.trust;

/// The DER of a PEM bundle takes three quarters of its length: 3 bytes for each 4 characters.
const der_share_numerator = 3;
const der_share_denominator = 4;

/// Makes the value, or prints why the run cannot start and returns null. `tls` is unset for a
/// run in cleartext.
pub fn make(
    io: std.Io,
    options: *const arguments.Options,
    origin: *const urls.Origin,
    environment: *const std.process.Environ.Map,
    crypto: stdx.crypto.Context,
    err: *std.Io.Writer,
    tls: *?worker.Tls,
) !bool {
    tls.* = null;
    if (origin.scheme != .https) return true;
    const pins: []const trust.Pin = options.pinned();
    const named = origin.host_kind == .name;
    if (options.pin_only) {
        tls.* = trust.pinned(crypto, pins, if (named) origin.host else null);
        return true;
    }
    if (!named) {
        // colibri's chain check matches a DNS name of the certificate, and no address.
        try err.print("paila: {s}: an https URL whose host is an address needs --pin-only --pin: a chain is checked against a name\n", .{origin.host});
        return false;
    }
    const buffer = try memory.slice(u8, constants.trust_store_bytes_max);
    var refused: []const u8 = "";
    const variable = environment.get(constants.trust_store_variable);
    const bundle = trust_store.read(io, options.cacert, variable, buffer, &refused) catch |failure| {
        switch (failure) {
            error.TrustStoreUnreadable => try err.print("paila: {s}: the CA bundle cannot be read, or holds over {d} bytes\n", .{ refused, buffer.len }),
            error.TrustStoreNotFound => try err.print("paila: no trust store found: name one with --cacert or SSL_CERT_FILE\n", .{}),
        }
        return false;
    };
    const der = try memory.slice(u8, bundle.bytes.len * der_share_numerator / der_share_denominator + 1);
    const anchor_storage = try memory.slice(trust.Anchor, trust.anchors_max);
    const anchors = trust.anchors(bundle.bytes, der, anchor_storage) catch {
        try err.print("paila: {s}: no CA bundle in PEM of {d} certificates at most\n", .{ bundle.path, trust.anchors_max });
        return false;
    };
    tls.* = trust.web_pki(crypto, anchors, origin.host, pins);
    return true;
}
