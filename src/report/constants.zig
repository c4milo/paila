//! The named numbers of the report (docs/design.md §11).

/// Nanoseconds in a microsecond, a millisecond and a second.
pub const ns_per_us: u64 = 1_000;
pub const ns_per_ms: u64 = 1_000_000;
pub const ns_per_s: u64 = 1_000_000_000;

/// The digits after the point of a time in seconds: one for each nanosecond.
pub const seconds_fraction_digits: u32 = 9;

/// The parts a success rate is written in, and its digits after the point.
pub const parts_per_million: u64 = 1_000_000;
pub const parts_per_million_digits: u32 = 6;

/// The parts a rate in requests a second and a worker's share are written in in the JSON, and
/// their digits after the point.
pub const per_mille: u64 = 1_000;
pub const per_mille_digits: u32 = 3;

/// The parts a worker's share is written in in the text, and their digits after the point.
pub const per_cent: u64 = 100;
pub const per_cent_digits: u32 = 2;

/// The digits between two commas of a count, and the base of a count.
pub const digits_per_group: u32 = 3;
pub const decimal: u64 = 10;

/// The most digits of a `u64`.
pub const u64_digits_max: u32 = 20;

/// Under this many units, a time shows two digits after the point, and under `one_digit_below`
/// one, so each time shows three significant digits.
pub const two_digits_below: u64 = 10;
pub const one_digit_below: u64 = 100;

/// The parts of a thousand in one part of a hundred: a share in parts of a thousand is a
/// percentage with one digit after the point.
pub const per_cent_of_per_mille: u64 = 10;

/// A color of the 256-color palette, by the part it plays in a terminal (decision 29).
pub const Color = enum(u8) {
    /// The background of the name's badge.
    badge = 99,
    /// The latency, and the live line's spinner and bar.
    accent = 205,
    /// The tool: the lateness, the protocol, and the verdict that names the tool.
    violet = 141,
    /// The latency from the send, and a 3xx status.
    cyan = 81,
    /// Answered requests, a 2xx status, and the verdict that names no side.
    green = 42,
    /// Refused and unanswered requests, a 4xx status, and a build that measures nothing.
    amber = 215,
    /// Failed requests, each error, a 5xx status, and the verdict that names the server.
    red = 203,
    /// Labels, and the words around the numbers.
    dim = 245,
    /// Borders, and the empty cells of a bar.
    faint = 240,
    /// The text of a badge on a light background.
    ink = 16,
    /// The text of the name's badge.
    white = 231,
};

/// The cells of a share's bar in a terminal, and the share of the planned requests that one
/// cell shows, in parts of a thousand: 20 cells show 0% to 20%.
pub const bar_cells: u64 = 20;
pub const per_mille_per_cell: u64 = 10;
/// Half a cell, which a share passes to fill the cell: the bar rounds to the nearest cell.
pub const per_mille_per_half_cell: u64 = per_mille_per_cell / 2;

/// The cells of the live line's bar of the plan's seconds.
pub const live_bar_cells: u64 = 16;

/// The frames of the live line's spinner, one each redraw.
pub const spinner = [_][]const u8{ "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" };

/// The spaces before each label.
pub const indent_columns: u32 = 2;

/// The columns of a label in a terminal, and of each value of the table of percentiles.
pub const label_columns: u32 = 11;
pub const value_columns: u32 = 11;
/// The values of each row of that table: p50, p99, p99.9 and the greatest.
pub const table_values: u32 = 4;

/// The bytes of one number as the report writes it, a time with its unit or a count with commas.
pub const number_bytes_max: u32 = 32;

/// The codes of a gRPC status, 0 to 16, and the name of each (gRPC's "Status codes and their use
/// in gRPC"), which the report writes under `--grpc` (decision 31).
pub const grpc_codes: u32 = 17;
pub const grpc_code_names = [_][]const u8{
    "OK",                 "CANCELLED",           "UNKNOWN",        "INVALID_ARGUMENT",
    "DEADLINE_EXCEEDED",  "NOT_FOUND",           "ALREADY_EXISTS", "PERMISSION_DENIED",
    "RESOURCE_EXHAUSTED", "FAILED_PRECONDITION", "ABORTED",        "OUT_OF_RANGE",
    "UNIMPLEMENTED",      "INTERNAL",            "UNAVAILABLE",    "DATA_LOSS",
    "UNAUTHENTICATED",
};

/// The first digit of each class of status: 2xx, 3xx, 4xx and 5xx.
pub const status_class_success: u32 = 2;
pub const status_class_redirect: u32 = 3;
pub const status_class_client: u32 = 4;
pub const status_per_class: u32 = 100;

/// The bytes of the help in a terminal, escapes included, and of one of its lines (decision 33):
/// about 9 KiB and 200 bytes.
pub const help_bytes_max: usize = 16_384;
pub const help_line_bytes_max: usize = 512;
