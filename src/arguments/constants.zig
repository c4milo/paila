//! The named limits of the command line (docs/design.md §10 and §12).

/// The worker threads a run may ask for.
pub const workers_max: u32 = 64;

/// The connections of a run, `-c`.
pub const connections_max: u32 = 1_024;

/// The requests one connection holds at once, `-s`: what one client connection of colibri v0.26.0
/// holds (`client.constants.limits.connection_requests_max`, decision 2 as amended).
pub const streams_max: u16 = 100;

/// `-s` over h11: the depth of colibri's pipeline, past which the client keeps a request waiting
/// for a response and the run would count that wait (decision 2 as amended).
pub const streams_h11_max: u16 = 16;

/// The requests a second of a run, `-r`.
pub const rate_max: u64 = 10_000_000;

/// The rates of one ladder, `-r` as a list (decision 34): colibri's ladder has 9, and 24 steps
/// hold each power of two from 1 req/s to `rate_max`. The owner ruled it on 2026-12-03.
pub const ladder_steps_max: u32 = 32;

/// The seconds of a plan, `-d`: a day (decision 26). Each worker holds a row of 72 bytes for
/// each second, 6 MiB for a day.
pub const seconds_max: u32 = 86_400;

/// The keys a run may pin, `--pin`.
pub const pins_max: u32 = 8;

/// The bytes of a pin: the SHA-256 of a SubjectPublicKeyInfo.
pub const pin_len: u32 = 32;

/// The greatest number of a core that `--cpus` names: Linux holds a thread to one of 1,024 cores.
pub const core_max: u16 = 1_023;

/// The most seconds of a warm-up (decision 23): ten minutes.
pub const warmup_seconds_max: u32 = 600;

/// The headers of `-H` and `--content-type` that a run holds, and the bytes of one's name (decision 24).
pub const headers_max: u32 = 16;
pub const header_name_bytes_max: u32 = 64;

/// The bytes of a method (decision 24): the longest registered method has 16.
pub const method_bytes_max: u32 = 32;

/// The requests of one burst of `--bursts`, and the least and the greatest time between two
/// bursts (decision 25): 100 µs to an hour.
pub const burst_requests_max: u64 = 100_000;
pub const burst_period_ns_min: u64 = 100 * ns_per_us;
pub const burst_period_ns_max: u64 = ns_per_hour;

/// Nanoseconds in each unit of a duration on the command line: `us`, `ms`, `s`, `m` and `h`.
pub const ns_per_us: u64 = 1_000;
pub const ns_per_ms: u64 = 1_000 * ns_per_us;
pub const ns_per_s: u64 = 1_000 * ns_per_ms;
pub const ns_per_minute: u64 = 60 * ns_per_s;
pub const ns_per_hour: u64 = 60 * ns_per_minute;

/// The least and the greatest time of `--bound` (decision 34): the range of the histogram, whose
/// narrowest counter is 1 µs and whose last counts 60 s.
pub const bound_ns_min: u64 = ns_per_us;
pub const bound_ns_max: u64 = 60 * ns_per_s;

/// The least and the greatest timeout of a request, `-t` (decision 26): 1 ms to an hour.
pub const timeout_ns_min: u64 = ns_per_ms;
pub const timeout_ns_max: u64 = ns_per_hour;
