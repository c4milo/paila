//! The random source of each TLS session: the operating system's entropy (colibri decision 175).
//! The program makes one, and each TLS value holds it through the program's
//! `stdx.crypto.Context`. This is the one file under `src/` that names a random source (the
//! determinism rule of tools/lint.zig). No histogram, plan or verdict reads it.
const std = @import("std");

pub const SecureRandom = struct {
    io: std.Io,

    /// Fills `bytes` from the system's entropy. A system with none cannot run TLS, so the
    /// program halts.
    fn fill(pointer: *anyopaque, bytes: []u8) void {
        const self: *SecureRandom = @ptrCast(@alignCast(pointer));
        self.io.randomSecure(bytes) catch |failure| std.debug.panic("paila: no entropy: {t}", .{failure});
    }

    /// The source as `stdx.crypto.init` takes it. `self` stays in place while a session runs.
    pub fn random(self: *SecureRandom) std.Random {
        return .{ .ptr = self, .fillFn = fill };
    }
};

test "the source fills each byte it is given" {
    var secure: SecureRandom = .{ .io = std.testing.io };
    const random = secure.random();
    var first: [32]u8 = @splat(0);
    var second: [32]u8 = @splat(0);
    random.bytes(&first);
    random.bytes(&second);
    // 32 bytes of entropy are zero, or equal twice, once in 2^256 runs.
    try std.testing.expect(!std.mem.allEqual(u8, &first, 0));
    try std.testing.expect(!std.mem.eql(u8, &first, &second));
}
