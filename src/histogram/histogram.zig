//! A log-linear histogram of fixed size (docs/design.md §8, decision 12). It counts values in
//! nanoseconds from 1 µs to 60 s with 3 significant digits: 2,048 counters of 1 µs, then 1,024
//! counters for each power of two above them. `record` takes one count of leading zeros, one
//! shift and one add. The module reads no clock and allocates nothing.
const std = @import("std");
const assert = std.debug.assert;

pub const constants = @import("constants.zig");

/// A quantile the report prints, in parts per million.
pub const Quantile = enum(u32) {
    p10 = 100_000,
    p25 = 250_000,
    p50 = 500_000,
    p75 = 750_000,
    p90 = 900_000,
    p95 = 950_000,
    p99 = 990_000,
    p99_9 = 999_000,
    p99_99 = 999_900,
};

pub const Histogram = struct {
    /// The values recorded, and their sum in nanoseconds, which saturates.
    count: u64,
    sum_ns: u64,
    /// The least and the greatest value recorded, exact. `min_ns` is `maxInt` while `count` is 0.
    min_ns: u64,
    max_ns: u64,
    /// The values over `constants.value_ns_max`, which also count in the counter of that value.
    over_range: u64,
    counts: [constants.counters]u64,

    pub fn init(histogram: *Histogram) void {
        histogram.* = .{
            .count = 0,
            .sum_ns = 0,
            .min_ns = std.math.maxInt(u64),
            .max_ns = 0,
            .over_range = 0,
            .counts = @splat(0),
        };
    }

    /// Counts one value.
    pub fn record(histogram: *Histogram, value_ns: u64) void {
        const index = index_of(value_ns);
        histogram.counts[index] += 1;
        histogram.count += 1;
        histogram.sum_ns +|= value_ns;
        histogram.min_ns = @min(histogram.min_ns, value_ns);
        histogram.max_ns = @max(histogram.max_ns, value_ns);
        if (value_ns > constants.value_ns_max) histogram.over_range += 1;
        assert(histogram.min_ns <= histogram.max_ns);
    }

    /// Adds the counts of `other`, as when the main thread adds each worker's histogram.
    pub fn merge(histogram: *Histogram, other: *const Histogram) void {
        assert(histogram != other);
        for (&histogram.counts, &other.counts) |*count, added| count.* += added;
        histogram.count += other.count;
        histogram.sum_ns +|= other.sum_ns;
        histogram.min_ns = @min(histogram.min_ns, other.min_ns);
        histogram.max_ns = @max(histogram.max_ns, other.max_ns);
        histogram.over_range += other.over_range;
    }

    /// The value at `quantile`: the upper bound of the counter where the running count reaches
    /// `ceil(quantile * count)`, and never past the greatest value recorded. 0 with no value.
    pub fn percentile_ns(histogram: *const Histogram, quantile: Quantile) u64 {
        if (histogram.count == 0) return 0;
        const parts: u128 = @intFromEnum(quantile);
        assert(parts > 0 and parts < constants.parts_per_million);
        const product = @as(u128, histogram.count) * parts;
        const target: u64 = @intCast((product + constants.parts_per_million - 1) / constants.parts_per_million);
        var running: u64 = 0;
        for (&histogram.counts, 0..) |count, index| {
            running += count;
            if (running >= target) return @min(upper_bound_ns(@intCast(index)), histogram.max_ns);
        }
        unreachable;
    }

    /// The values recorded at `value_ns` or more, where `value_ns` is a whole count of
    /// microseconds inside the linear part, so a counter starts at it.
    pub fn count_from(histogram: *const Histogram, value_ns: u64) u64 {
        assert(value_ns % constants.ns_per_us == 0 and value_ns / constants.ns_per_us < constants.linear_counters);
        var counted: u64 = 0;
        for (histogram.counts[index_of(value_ns)..]) |count| counted += count;
        assert(counted <= histogram.count);
        return counted;
    }

    /// The mean of the values recorded, or 0 with no value.
    pub fn mean_ns(histogram: *const Histogram) u64 {
        if (histogram.count == 0) return 0;
        return histogram.sum_ns / histogram.count;
    }
};

/// The counter that counts `value_ns`. A value past the range counts in the counter of
/// `constants.value_ns_max`.
pub fn index_of(value_ns: u64) u32 {
    const value_us = @min(value_ns, constants.value_ns_max) / constants.ns_per_us;
    // The octave is how far the value's highest bit is past the linear part, 0 inside it.
    const highest_bit = @bitSizeOf(u64) - 1 - @as(u32, @clz(value_us | (constants.linear_counters - 1)));
    const octave: u6 = @intCast(highest_bit - constants.octave_bits);
    // Inside an octave the value's top bit is set, so `scaled` is in the upper half of a linear
    // part, and the counters of the octaves follow one another with no gap.
    const scaled: u32 = @intCast(value_us >> octave);
    const index = (@as(u32, octave) << constants.octave_bits) + scaled;
    assert(index < constants.counters);
    return index;
}

/// The least value, in microseconds, that counter `index` counts.
fn lower_bound_us(index: u32) u64 {
    assert(index < constants.counters);
    if (index < constants.linear_counters) return index;
    const octave: u6 = @intCast((index >> constants.octave_bits) - 1);
    const scaled: u64 = (index & (constants.octave_counters - 1)) + constants.octave_counters;
    return scaled << octave;
}

/// The greatest value, in nanoseconds, that counter `index` counts.
pub fn upper_bound_ns(index: u32) u64 {
    const lower_us = lower_bound_us(index);
    const octave: u6 = if (index < constants.linear_counters) 0 else @intCast((index >> constants.octave_bits) - 1);
    const width_us = @as(u64, 1) << octave;
    return (lower_us + width_us) * constants.ns_per_us - 1;
}

const testing = std.testing;

/// A fixed sequence of values for the properties below: SplitMix64, so a failure names its seed.
const Sequence = struct {
    state: u64,

    const increment: u64 = 0x9E3779B97F4A7C15;
    const multiplier_first: u64 = 0xBF58476D1CE4E5B9;
    const multiplier_second: u64 = 0x94D049BB133111EB;
    const shift_first: u6 = 30;
    const shift_second: u6 = 27;
    const shift_last: u6 = 31;
    /// The magnitudes a value is drawn from: 2^36 ns is past 60 s.
    const magnitudes: u64 = 37;

    fn next(sequence: *Sequence) u64 {
        sequence.state +%= increment;
        var mixed = sequence.state;
        mixed = (mixed ^ (mixed >> shift_first)) *% multiplier_first;
        mixed = (mixed ^ (mixed >> shift_second)) *% multiplier_second;
        return mixed ^ (mixed >> shift_last);
    }

    /// A value whose magnitude is spread over the whole range, from under 1 µs to 60 s.
    fn value_ns(sequence: *Sequence) u64 {
        const bits: u6 = @intCast(sequence.next() % magnitudes);
        return sequence.next() % ((@as(u64, 1) << bits) + 1) % (constants.value_ns_max + 1);
    }
};

test "design §8: the counters follow one another with no gap and no overlap" {
    var index: u32 = 0;
    while (index < constants.counters - 1) : (index += 1) {
        const lower_ns = lower_bound_us(index) * constants.ns_per_us;
        try testing.expectEqual(index, index_of(lower_ns));
        try testing.expectEqual(index, index_of(@min(upper_bound_ns(index), constants.value_ns_max)));
        try testing.expectEqual(upper_bound_ns(index) + 1, lower_bound_us(index + 1) * constants.ns_per_us);
        if (upper_bound_ns(index) >= constants.value_ns_max) break;
    }
    try testing.expect(index > constants.linear_counters);
}

test "design §8: a counter is 1 µs wide, or under 0.1% of its value" {
    var sequence: Sequence = .{ .state = 1 };
    for (0..100_000) |_| {
        const value = sequence.value_ns();
        const index = index_of(value);
        const lower_ns = lower_bound_us(index) * constants.ns_per_us;
        const upper_ns = upper_bound_ns(index);
        try testing.expect(lower_ns <= value and value <= upper_ns);
        const width_ns = upper_ns - lower_ns + 1;
        try testing.expect(width_ns == constants.ns_per_us or width_ns * 1000 <= lower_ns);
    }
}

test "design §8: a value under 1 µs counts in the first counter, and one over 60 s in over_range" {
    var histogram: Histogram = undefined;
    histogram.init();
    histogram.record(0);
    histogram.record(999);
    try testing.expectEqual(2, histogram.counts[0]);
    try testing.expectEqual(0, histogram.over_range);
    histogram.record(constants.value_ns_max);
    try testing.expectEqual(0, histogram.over_range);
    histogram.record(constants.value_ns_max + 1);
    histogram.record(std.math.maxInt(u64));
    try testing.expectEqual(2, histogram.over_range);
    try testing.expectEqual(3, histogram.counts[index_of(constants.value_ns_max)]);
    try testing.expectEqual(5, histogram.count);
    try testing.expectEqual(std.math.maxInt(u64), histogram.max_ns);
    try testing.expectEqual(0, histogram.min_ns);
}

/// The value at `quantile` of `sorted`, by the definition `percentile_ns` states.
fn exact_percentile(sorted: []const u64, quantile: Quantile) u64 {
    const parts: u64 = @intFromEnum(quantile);
    const target = (sorted.len * parts + constants.parts_per_million - 1) / constants.parts_per_million;
    return sorted[@max(target, 1) - 1];
}

test "design §8: each percentile is within a counter of the same percentile of a sorted array" {
    var values: [20_000]u64 = undefined;
    for ([_]u64{ 2, 3, 5 }) |seed| {
        var sequence: Sequence = .{ .state = seed };
        var histogram: Histogram = undefined;
        histogram.init();
        for (&values) |*value| {
            value.* = sequence.value_ns();
            histogram.record(value.*);
        }
        std.mem.sort(u64, &values, {}, std.sort.asc(u64));
        inline for (@typeInfo(Quantile).@"enum".fields) |field| {
            const quantile: Quantile = @enumFromInt(field.value);
            const exact = exact_percentile(&values, quantile);
            const got = histogram.percentile_ns(quantile);
            // The answer is the upper bound of the exact value's counter, or the greatest value.
            try testing.expectEqual(@min(upper_bound_ns(index_of(exact)), values[values.len - 1]), got);
            try testing.expect(got >= exact);
        }
        try testing.expectEqual(values[0], histogram.min_ns);
        try testing.expectEqual(values[values.len - 1], histogram.max_ns);
    }
}

test "design §8: a percentile of one value is that value, and of no value is 0" {
    var histogram: Histogram = undefined;
    histogram.init();
    try testing.expectEqual(0, histogram.percentile_ns(.p50));
    try testing.expectEqual(0, histogram.mean_ns());
    histogram.record(1_234_567);
    try testing.expectEqual(1_234_567, histogram.percentile_ns(.p10));
    try testing.expectEqual(1_234_567, histogram.percentile_ns(.p99_99));
    try testing.expectEqual(1_234_567, histogram.mean_ns());
}

test "design §8: p99.9 of 1,000 values is the greatest, and p99 is the tenth from the top" {
    var histogram: Histogram = undefined;
    histogram.init();
    // 990 values of 100 µs, nine of 2 ms and one of 50 ms.
    for (0..990) |_| histogram.record(100_000);
    for (0..9) |_| histogram.record(2_000_000);
    histogram.record(50_000_000);
    try testing.expectEqual(upper_bound_ns(index_of(100_000)), histogram.percentile_ns(.p99));
    try testing.expectEqual(upper_bound_ns(index_of(2_000_000)), histogram.percentile_ns(.p99_9));
    try testing.expectEqual(50_000_000, histogram.percentile_ns(.p99_99));
    try testing.expectEqual((990 * 100_000 + 9 * 2_000_000 + 50_000_000) / 1000, histogram.mean_ns());
}

test "decision 21: count_from counts the values at a bound or past it, and none under it" {
    var histogram: Histogram = undefined;
    histogram.init();
    try testing.expectEqual(0, histogram.count_from(100_000));
    // 99.999 µs is under the bound, 100 µs is at it, and 50 ms is past the linear part.
    for ([_]u64{ 0, 1_000, 99_999, 100_000, 100_999, 101_000, 2_047_000, 50_000_000 }) |value| histogram.record(value);
    try testing.expectEqual(5, histogram.count_from(100_000));
    try testing.expectEqual(8, histogram.count_from(0));
    try testing.expectEqual(3, histogram.count_from(101_000));
}

test "design §8: the merge of two histograms is one histogram of both sets of values" {
    var sequence: Sequence = .{ .state = 7 };
    var first: Histogram = undefined;
    var second: Histogram = undefined;
    var both: Histogram = undefined;
    first.init();
    second.init();
    both.init();
    for (0..5_000) |step| {
        const value = sequence.value_ns() + (step % 3) * constants.value_ns_max;
        if (step % 2 == 0) first.record(value) else second.record(value);
        both.record(value);
    }
    first.merge(&second);
    try testing.expectEqualSlices(u64, &both.counts, &first.counts);
    try testing.expectEqual(both.count, first.count);
    try testing.expectEqual(both.sum_ns, first.sum_ns);
    try testing.expectEqual(both.min_ns, first.min_ns);
    try testing.expectEqual(both.max_ns, first.max_ns);
    try testing.expectEqual(both.over_range, first.over_range);
    try testing.expect(first.over_range > 0);
    // A merge of an empty histogram changes nothing, the least value included.
    var empty: Histogram = undefined;
    empty.init();
    first.merge(&empty);
    try testing.expectEqual(both.min_ns, first.min_ns);
    try testing.expectEqual(both.count, first.count);
}

test "design §8: a merge keeps the least and the greatest value of both histograms" {
    var low: Histogram = undefined;
    var high: Histogram = undefined;
    low.init();
    high.init();
    low.record(100);
    high.record(500);
    var merged = high;
    merged.merge(&low);
    try testing.expectEqual(100, merged.min_ns);
    try testing.expectEqual(500, merged.max_ns);
    merged = low;
    merged.merge(&high);
    try testing.expectEqual(100, merged.min_ns);
    try testing.expectEqual(500, merged.max_ns);
}
