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
