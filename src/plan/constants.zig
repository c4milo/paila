//! The named limits of the plan (docs/design.md §5, §6 and §12).

/// Nanoseconds in a second.
pub const ns_per_s: u64 = 1_000_000_000;

/// The requests one worker's queue holds. An entry is 16 bytes, so a queue is 4 MiB. At 160,000
/// requests a second for one worker, a full queue is 1.6 s of the plan.
pub const queue_requests_max: u32 = 262_144;

/// The connections one worker's window counts.
pub const connections_max: u32 = 1_024;

/// The requests of one plan: `rate_max * (seconds_max + warmup_seconds_max)` of the command
/// line, 10,000,000 requests a second for a day and ten minutes.
pub const requests_max: u64 = 870_000_000_000;
