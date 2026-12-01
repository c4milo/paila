//! The named limits of the verdict (docs/design.md §9 and §12, decision 13).

/// The p99.9 send lateness, of the requests that were not queued, at or past which the worker
/// itself sent late: 100 µs.
pub const tool_lateness_ns_max: u64 = 100_000;

/// The share of the plan's time, in parts of a thousand, at or past which a worker's CPU time
/// means that it had no idle time: 0.9.
pub const worker_busy_per_mille_max: u64 = 900;

/// The parts that `worker_busy_per_mille_max` counts in.
pub const per_mille: u64 = 1_000;
