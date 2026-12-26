//! The CA bundle of a run over `https` (docs/design.md §10, decision 9): the file `--cacert`
//! names, or else the operating system's trust store. The store is the file that the
//! environment's `SSL_CERT_FILE` names, or else the first of `constants.trust_store_paths` that
//! the program can read.
const std = @import("std");
const constants = @import("constants.zig");

pub const Error = error{ TrustStoreNotFound, TrustStoreUnreadable };

/// A bundle and the path it came from, which an error message names.
pub const Bundle = struct {
    path: []const u8,
    bytes: []const u8,
};

/// Reads the bundle into `buffer`. `variable` is the value of the environment's
/// `constants.trust_store_variable`, or null when it is not set. `refused` gets the path of a file
/// that was named and could not be read.
pub fn read(io: std.Io, cacert: ?[]const u8, variable: ?[]const u8, buffer: []u8, refused: *[]const u8) Error!Bundle {
    if (cacert orelse named_store(variable)) |named| {
        // A file that the caller named is the one to read: no other stands in for it.
        refused.* = named;
        const bytes = whole(io, named, buffer) orelse return error.TrustStoreUnreadable;
        return .{ .path = named, .bytes = bytes };
    }
    for (constants.trust_store_paths) |path| {
        const bytes = whole(io, path, buffer) orelse continue;
        return .{ .path = path, .bytes = bytes };
    }
    return error.TrustStoreNotFound;
}

/// The whole file at `path`, or null when it cannot be read or does not fit `buffer`. A read that
/// fills the buffer may have left bytes in the file, so it counts as one that does not fit.
fn whole(io: std.Io, path: []const u8, buffer: []u8) ?[]const u8 {
    const bytes = std.Io.Dir.cwd().readFile(io, path, buffer) catch return null;
    return if (bytes.len == buffer.len) null else bytes;
}

/// The store that the environment names. An empty value names none.
fn named_store(variable: ?[]const u8) ?[]const u8 {
    const value = variable orelse return null;
    return if (value.len == 0) null else value;
}

test "decision 9: a named bundle is the one read, and a missing one is no fallback" {
    const io = std.testing.io;
    var buffer: [64]u8 = undefined;
    var refused: []const u8 = "";
    try std.testing.expectError(error.TrustStoreUnreadable, read(io, "/paila/no/such/bundle.pem", null, &buffer, &refused));
    try std.testing.expectEqualStrings("/paila/no/such/bundle.pem", refused);
    // The environment names the store when the command line names none.
    try std.testing.expectError(error.TrustStoreUnreadable, read(io, null, "/paila/no/such/store.pem", &buffer, &refused));
    try std.testing.expectEqualStrings("/paila/no/such/store.pem", refused);
    // The command line's file comes before the environment's.
    try std.testing.expectError(error.TrustStoreUnreadable, read(io, "/paila/no/such/bundle.pem", "/paila/no/such/store.pem", &buffer, &refused));
    try std.testing.expectEqualStrings("/paila/no/such/bundle.pem", refused);
    // An empty value names no store: the program tries the system's paths. Each is longer than
    // this buffer or absent, so none is read.
    refused = "";
    try std.testing.expectError(error.TrustStoreNotFound, read(io, null, "", &buffer, &refused));
    try std.testing.expectEqualStrings("", refused);
}
