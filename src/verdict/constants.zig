//! The named limits of the verdict (docs/design.md §9 and §12, decision 13).

/// The send lateness at or past which a request left late: 100 µs. It counts only the requests
/// that found a free stream at their planned instant, so the worker itself sent them late.
pub const tool_lateness_ns_max: u64 = 100_000;

/// The share of those requests, in parts of a thousand, at or past which the tool was the limit:
/// 0.1 (decision 21). One late send in a thousand is noise of the machine. One in ten is a
/// worker that does not keep its plan.
pub const tool_late_per_mille_max: u64 = 100;

/// The share of the planned requests, in parts of a thousand, that waited for a stream or a
/// connection, at or past which the server was the limit: 0.1 (decision 21). A few requests that
/// wait behind one slow response are noise too.
pub const server_waited_per_mille_max: u64 = 100;

/// The parts that both shares count in.
pub const per_mille: u64 = 1_000;
