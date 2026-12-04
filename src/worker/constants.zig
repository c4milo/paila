//! The named limits of a worker (docs/design.md §7 and §12).
const builtin = @import("builtin");

/// Nanoseconds in a millisecond and in a second.
pub const ns_per_ms: u64 = 1_000_000;
pub const ns_per_us: u64 = 1_000;
pub const ns_per_s: u64 = 1_000_000_000;

/// The connections one worker holds. A tag of an operation names a connection in 16 bits.
pub const connections_max: u32 = 1_024;

/// The requests one connection holds at once: colibri's
/// `client.constants.limits.connection_requests_max` (decision 2 as amended). An h2 or h3
/// connection runs them as streams. The client of each connection of a run whose `-s` passes
/// `narrow_streams_max` holds this many, and the worker maps the slots of `-s` alone.
pub const streams_max: u16 = 100;

/// The requests that the client of each connection holds in a run whose `-s` is this or less
/// (decision 2 as amended on 2026-12-04). Before colibri v0.26.3, colibri's client read each of
/// its slots on each event, so a client of `streams_max` took about six times the CPU of one of 16.
/// From v0.26.3 the two take about the same CPU, and a narrow client maps less memory.
pub const narrow_streams_max: u16 = 16;

/// The requests one h11 connection holds at once: the depth of colibri's pipeline,
/// `h11.constants.limits.pipeline_depth_max`. The connection sends them one after another before
/// the first response (RFC 9112 §9.3.2, decision 18), and the client sends no more.
pub const streams_h11_max: u16 = 16;

/// The bytes of one response's body. A longer body ends `too_large` (decision 16).
pub const response_body_bytes_max: u32 = 16_384;

/// The bytes of a gRPC response's header section, and of its trailer section, that one slot
/// holds (decision 31). colibri copies each field line with its name, its value and 4 bytes, and
/// ends an exchange whose section does not fit `too_large`. A run without `--grpc` gives colibri
/// no room, and colibri drops both sections.
pub const grpc_section_bytes_max: u32 = 4_096;

/// The codes of a gRPC status, 0 to 16 (gRPC's "Status codes and their use in gRPC").
pub const grpc_codes: u32 = 17;

/// From the last preamble's end to the start of the plan, so each worker reads the start before
/// it comes.
pub const start_margin_ns: u64 = 10 * ns_per_ms;

/// How long a worker that waits for the start sleeps between two reads of it.
pub const start_poll_ns: u64 = ns_per_ms;

/// The longest preamble: colibri's bound on a connect. A connection with no response by then
/// counts as `preamble failed`, and the plan starts.
pub const preamble_ns_max: u64 = 10 * ns_per_s;

/// The wait for responses after the plan's last instant (decision 10).
pub const drain_ns_max: u64 = 5 * ns_per_s;

/// The wait for the connections to close after the drain. A worker that still holds one then
/// ends, since the process ends with it.
pub const stop_ns_max: u64 = ns_per_s;

/// A worker's timed wait ends this long before its deadline, and the worker polls the loop from
/// there to it (decision 28). On a virtual machine measured on 2026-12-02, a core that slept
/// 2.5 ms woke 121 µs late at p50: the margin covers that wake, and polls at most this long for
/// each deadline.
pub const wake_margin_ns: u64 = 200 * ns_per_us;

/// The longest wait of one tick, so a worker reads its phase's deadline at least this often.
pub const tick_wait_ns_max: u64 = 100 * ns_per_ms;

/// How often the worker looks for a request past its timeout (decision 26): a tenth of the
/// timeout, and 1 ms at the least. So a request ends between its timeout and a tenth past it.
pub const timeout_scan_divisor: u64 = 10;
pub const timeout_scan_ns_min: u64 = ns_per_ms;

/// The events one tick returns.
pub const events_per_tick_max: u32 = 256;

/// The passes of turns in one cycle. A turn whose handler ran asks for another at once
/// (colibri's decision 183), and a pass past this number waits for the next cycle.
pub const turn_passes_max: u32 = 4;

/// The statuses a worker counts apart: 0 to 599. A status past them counts as 599.
pub const status_codes: u32 = 600;

/// The decades of send lateness that the progress line reads: under 1 µs, 10 µs, 100 µs, 1 ms,
/// 10 ms, 100 ms and 1 s, and past 1 s.
pub const lateness_decades: u32 = 8;

/// The upper bound of the first decade, 1 µs, and the factor from one decade to the next.
pub const lateness_decade_first_ns: u64 = 1_000;
pub const lateness_decade_factor: u64 = 10;

/// The kinds of operation one socket may have in flight at once: a connect, a receive, a send, a
/// shutdown and a close.
pub const socket_operations_max: u32 = 6;

/// The receive buffers of a worker's UDP sockets, which one tick may fill: the events of a tick.
pub const datagram_buffers: u16 = 256;

/// The bytes one receive buffer holds (decision 20). On Linux the kernel coalesces the datagrams
/// of one peer into one receive of 65,535 bytes at most, Rotor's `coalesced_bytes_max`, and Rotor
/// turns that off for a socket whose buffers hold less. On another system a buffer holds one
/// datagram: colibri sends and takes QUIC datagrams of 1,500 bytes at most, and a longer one is
/// dropped, as a lost one is.
pub const datagram_buffer_bytes: u32 = if (builtin.os.tag == .linux) 65_535 else 2_048;

/// The cycles of one run: a bound on the worker's loop that no run meets.
pub const cycles_max: u64 = 1 << 48;
