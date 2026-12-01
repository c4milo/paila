//! The named numbers of the program (docs/design.md §10 and §12).

/// paila's version, which build.zig.zon states too.
pub const version = "0.0.0";

/// The release of colibri that build.zig.zon pins.
pub const colibri_version = "0.25.0";

/// The arguments of one command line. The flags of docs/design.md §10 with their values, and
/// eight pins, are 42.
pub const arguments_max: u32 = 64;

/// The bytes of the URL file: 4,096 URLs of 2,048 bytes and their line ends.
pub const urls_file_bytes_max: usize = 4_096 * 2_049;

/// The bytes the program holds of its output before it writes them.
pub const output_buffer_bytes: usize = 16_384;

/// How long the main thread sleeps between two reads of the workers' state, in milliseconds:
/// while it waits for the preambles, and while it waits for the run's end.
pub const poll_ms: u64 = 1;

/// The reads of the workers' state while the preambles run: the preamble's bound of 10 s, and a
/// second more.
pub const ready_polls_max: u64 = 11_000;

/// The time between two progress lines, in milliseconds.
pub const progress_period_ms: u64 = 1_000;

/// How long the main thread sleeps at once inside that time, so it ends soon after the run.
pub const progress_step_ms: u64 = 20;

/// The progress lines of the longest run: a plan of an hour and its drain.
pub const progress_lines_max: u64 = 3_700;

/// Nanoseconds in a second.
pub const ns_per_s: u64 = 1_000_000_000;

/// The addresses a lookup of one name gives the program room for.
pub const lookup_addresses_max: u32 = 16;

/// The exit status: the plan ran, the plan could not start, and a wrong argument.
pub const exit_ran: u8 = 0;
pub const exit_not_started: u8 = 1;
pub const exit_usage: u8 = 2;
