//! The named numbers of the program (docs/design.md §10 and §12).

/// paila's version, which build.zig.zon states too.
pub const version = "0.4.0";

/// The release of colibri that build.zig.zon pins.
pub const colibri_version = "0.26.5";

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

/// The time between two redraws of the live progress line in a terminal: ten a second
/// (decision 29).
pub const live_redraw_ms: u64 = 100;

/// Milliseconds in a second.
pub const ms_per_s: u64 = 1_000;

/// The progress lines of the longest run: a plan of an hour and its drain.
pub const progress_lines_max: u64 = 3_700;

/// The main thread's waits of `progress_step_ms` for each worker's end: the longest run, a day
/// of steps and a warm-up of 600 s, a drain of 5 s after each of 32 steps, a stop of 1 s, and a
/// minute more. Each wait of a ladder's last moments is no shorter.
pub const ladder_waits_max: u64 = (86_400 + 600 + 32 * 5 + 1 + 60) * ms_per_s / progress_step_ms;

/// Nanoseconds in a second.
pub const ns_per_s: u64 = 1_000_000_000;

/// The system's hosts file and its resolver configuration, and the bytes the program reads of
/// each. A longer file is read as far as its buffer.
pub const hosts_path = "/etc/hosts";
pub const hosts_file_bytes_max: usize = 1 << 20;
pub const resolv_conf_path = "/etc/resolv.conf";
pub const resolv_conf_bytes_max: usize = 16 * 1024;

/// The lookups cocuyo's engine holds at once: the program asks one question at a time.
pub const resolver_lookups: u16 = 2;
/// The events one tick of the resolver's loop returns.
pub const resolver_events_max: usize = 64;
/// The longest wait of one tick of the resolver's loop, and the ticks of one question: 60 s, past
/// the timeouts of any `resolv.conf`.
pub const resolver_tick_ns: u64 = 100_000_000;
pub const resolver_ticks_max: u32 = 600;

/// The exit status: the plan ran, the plan could not start, and a wrong argument. A plan that
/// ran and whose requests got no response at all exits with `exit_none_answered` (decision
/// 27), after its report.
pub const exit_ran: u8 = 0;
pub const exit_not_started: u8 = 1;
pub const exit_none_answered: u8 = 3;
/// The bytes of the CA bundle the program reads: Mozilla's roots take under a quarter of it.
pub const trust_store_bytes_max: usize = 1 << 20;

/// The variable that names the system's trust store, as OpenSSL reads it.
pub const trust_store_variable = "SSL_CERT_FILE";

/// Where a system keeps its trust store as one PEM bundle, in the order the program tries them:
/// Debian and Ubuntu, Fedora and RHEL, openSUSE, and Alpine, macOS and the BSDs. The list is
/// recalled from Go's `crypto/x509`, and not read from it in this work.
pub const trust_store_paths = [_][]const u8{
    "/etc/ssl/certs/ca-certificates.crt",
    "/etc/pki/tls/certs/ca-bundle.crt",
    "/etc/ssl/ca-bundle.pem",
    "/etc/ssl/cert.pem",
};

pub const exit_usage: u8 = 2;

/// The bytes of the system's name, release and machine in the report, and of `/proc/cpuinfo`
/// that the tool reads for the CPU's model: the first core's lines hold it.
pub const system_name_bytes_max: usize = 256;
pub const cpu_info_bytes_max: usize = 4_096;

/// The bytes of a request's body that `--body-file` reads from a file (decision 24): 1 MiB.
pub const body_bytes_max: usize = 1 << 20;

/// The seed of `--arrivals random` with no `--seed` (decision 25).
pub const seed_default: u64 = 1;
