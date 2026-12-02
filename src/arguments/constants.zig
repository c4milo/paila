//! The named limits of the command line (docs/design.md §10 and §12).

/// The worker threads a run may ask for.
pub const workers_max: u32 = 64;

/// The connections of a run, `-c`.
pub const connections_max: u32 = 1_024;

/// The requests one connection holds at once, `-p`: what one client connection of colibri v0.25.0
/// holds (`client.constants.limits.requests_max`, docs/decisions.md decision 2).
pub const streams_max: u16 = 16;

/// The requests a second of a run, `-q`.
pub const rate_max: u64 = 10_000_000;

/// The seconds of a plan, `-z`: an hour.
pub const seconds_max: u32 = 3_600;

/// The keys a run may pin, `--pin`.
pub const pins_max: u32 = 8;

/// The bytes of a pin: the SHA-256 of a SubjectPublicKeyInfo.
pub const pin_len: u32 = 32;

/// The greatest number of a core that `--cpus` names: Linux holds a thread to one of 1,024 cores.
pub const core_max: u16 = 1_023;

/// The most seconds of a warm-up (decision 23): ten minutes.
pub const warmup_seconds_max: u32 = 600;

/// The headers of `-H` and `-T` that a run holds, and the bytes of one's name (decision 24).
pub const headers_max: u32 = 16;
pub const header_name_bytes_max: u32 = 64;

/// The bytes of a method (decision 24): the longest registered method has 16.
pub const method_bytes_max: u32 = 32;
