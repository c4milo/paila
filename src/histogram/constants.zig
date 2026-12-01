//! The named limits of the histogram (docs/design.md §8 and §12, decision 12).
const std = @import("std");
const assert = std.debug.assert;

/// Nanoseconds in a microsecond, the width of the narrowest counter.
pub const ns_per_us: u64 = 1_000;

/// The least value a counter tells apart: 1 µs. A value under it counts in the first counter.
pub const value_ns_min: u64 = ns_per_us;

/// Nanoseconds in a second.
pub const ns_per_s: u64 = 1_000_000_000;

/// The greatest value in range: 60 s. A value over it counts in the counter of 60 s, and in
/// `Histogram.over_range`.
pub const value_ns_max: u64 = 60 * ns_per_s;

/// The bits of the linear part. Three significant digits need 2 * 10^3 counters of one unit, and
/// 2^11 is the first power of two past that.
pub const linear_bits: u6 = 11;

/// The counters of the linear part: values of 0 µs to 2,047 µs, 1 µs wide each.
pub const linear_counters: u32 = 1 << linear_bits;

/// The counters of each power of two above the linear part: the upper half of a linear part, so
/// each is at most 1/1,024 of its value wide.
pub const octave_counters: u32 = linear_counters / 2;

/// The bits of `octave_counters`.
pub const octave_bits: u6 = linear_bits - 1;

/// The powers of two above the linear part that hold a value up to `value_ns_max`: 2^11 µs to
/// 2^26 µs.
pub const octaves: u32 = 15;

/// The counters of one histogram: 17,408, which are 136 KiB.
pub const counters: u32 = linear_counters + octaves * octave_counters;

/// The parts a quantile is written in: 999,000 is p99.9.
pub const parts_per_million: u64 = 1_000_000;

comptime {
    const value_us_max = value_ns_max / ns_per_us;
    // The last octave holds `value_ns_max`, and the octave before it does not.
    assert(value_us_max < (@as(u64, linear_counters) << octaves));
    assert(value_us_max >= (@as(u64, linear_counters) << (octaves - 1)));
    assert(counters == 17_408);
}
