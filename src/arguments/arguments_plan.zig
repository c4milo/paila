//! The flags of the plan's shape (docs/design.md §10): the patterns of decision 25, and the
//! ladder of rates and its bound of decision 34. Each function is pure.
const std = @import("std");
const assert = std.debug.assert;
const constants = @import("constants.zig");
const arguments = @import("arguments.zig");
const value_module = @import("arguments_value.zig");

const ParseError = arguments.ParseError;
const Options = arguments.Options;

/// The percentiles that `--bound` names (decision 34).
pub const BoundPercentile = enum {
    p50,
    p90,
    p99,
    p99_9,

    /// The name the command line and the output give the percentile.
    pub fn name(percentile: BoundPercentile) []const u8 {
        for (percentile_names) |entry| {
            if (entry[1] == percentile) return entry[0];
        }
        unreachable;
    }
};

const percentile_names = [_]struct { []const u8, BoundPercentile }{
    .{ "p50", .p50 },
    .{ "p90", .p90 },
    .{ "p99", .p99 },
    .{ "p99.9", .p99_9 },
};

/// `--bound`: a step of a ladder holds while this percentile of its latency is at most `ns`.
pub const Bound = struct {
    percentile: BoundPercentile,
    ns: u64,
};

/// `-r`: one rate, or a ladder of 2 to `ladder_steps_max` rates, each higher than the one before
/// (decision 34). `options.rate` is the first.
pub fn rates_of(options: *Options, value: []const u8) ParseError!void {
    var iterator = std.mem.splitScalar(u8, value, ',');
    var count: u32 = 0;
    for (0..constants.ladder_steps_max) |_| {
        const text = iterator.next() orelse break;
        const rate = try value_module.rate_of(text, constants.rate_max);
        if (count > 0 and rate <= options.ladder[count - 1]) return error.InvalidValue;
        options.ladder[count] = rate;
        count += 1;
    }
    if (iterator.next() != null) return error.OutOfRange;
    assert(count >= 1 and count <= constants.ladder_steps_max);
    options.ladder_count = count;
    options.rate = options.ladder[0];
}

/// `--bound <percentile>=<time>`, as `p99=10ms`: the time is in the histogram's range.
pub fn bound_of(value: []const u8) ParseError!Bound {
    const equals = std.mem.indexOfScalar(u8, value, '=') orelse return error.InvalidValue;
    const percentile = percentile_of(value[0..equals]) orelse return error.InvalidValue;
    const ns = try value_module.duration_ns_of(value[equals + 1 ..], constants.bound_ns_min, constants.bound_ns_max);
    return .{ .percentile = percentile, .ns = ns };
}

fn percentile_of(text: []const u8) ?BoundPercentile {
    for (percentile_names) |entry| {
        if (std.mem.eql(u8, entry[0], text)) return entry[1];
    }
    return null;
}

/// The checks of the pattern's flags (decision 25): one pattern at most, and each with what it
/// needs.
pub fn require_pattern(options: *const Options) ParseError!void {
    const bursts = options.burst_count > 0;
    assert(bursts == (options.burst_period_ns > 0));
    if (bursts and options.rate > 0) return error.BurstAndRate;
    const patterns = @as(u32, @intFromBool(bursts)) + @intFromBool(options.random) + @intFromBool(options.ramp_to != null);
    if (patterns > 1) return error.PatternsConflict;
    if (options.seed != null and !options.random) return error.SeedNeedsRandom;
    if (options.ramp_to != null and options.warmup_seconds > 0) return error.RampAndWarmup;
    if (bursts and @as(u128, options.burst_count) * constants.ns_per_s > @as(u128, constants.rate_max) * options.burst_period_ns) return error.BurstsTooFast;
}

/// The checks of a ladder (decision 34): a bound judges the steps of a ladder, a ladder holds
/// each rate for its step, and its steps together run a day at most. `require_pattern` refuses
/// bursts beside any rate.
pub fn require_ladder(options: *const Options) ParseError!void {
    const ladder = options.is_ladder();
    if (options.bound != null and !ladder) return error.BoundNeedsLadder;
    if (!ladder) return;
    if (options.ramp_to != null) return error.LadderAndRamp;
    if (@as(u64, options.seconds) * options.ladder_count > constants.seconds_max) return error.LadderTooLong;
}

const testing = std.testing;
const parse = arguments.parse;

fn expect_refusal(expected: ParseError, argument: []const u8, line: []const []const u8) !void {
    var refusal: arguments.Refusal = .{};
    try testing.expectError(expected, parse(line, &refusal));
    try testing.expectEqualStrings(argument, refusal.argument);
}

/// The comptime branches of writing one rate of `rising`.
const rising_quota_per_rate = 1_000;

/// The rates 1 to `count`, as one value of `-r`.
fn rising(comptime count: u32) []const u8 {
    @setEvalBranchQuota(rising_quota_per_rate * count);
    comptime var text: []const u8 = "1";
    inline for (1..count) |index| text = text ++ std.fmt.comptimePrint(",{d}", .{index + 1});
    return text;
}

test "decision 34: -r takes one rate, or a list of rising rates, 32 at most" {
    var refusal: arguments.Refusal = .{};
    const base = [_][]const u8{ "-d", "2s", "-c", "1", "http://h/" };
    const one = try parse(&(.{ "-r", "5k" } ++ base), &refusal);
    try testing.expect(!one.is_ladder());
    try testing.expectEqualSlices(u64, &.{5_000}, one.rates());
    const ladder = try parse(&(.{ "-r", "1k,2.5k,4k" } ++ base), &refusal);
    try testing.expect(ladder.is_ladder());
    try testing.expectEqual(1_000, ladder.rate);
    try testing.expectEqualSlices(u64, &.{ 1_000, 2_500, 4_000 }, ladder.rates());
    const longest = try parse(&(.{ "-r", comptime rising(constants.ladder_steps_max) } ++ base), &refusal);
    try testing.expectEqual(constants.ladder_steps_max, longest.rates().len);
    try testing.expectEqual(constants.ladder_steps_max, longest.rates()[constants.ladder_steps_max - 1]);
    try expect_refusal(error.OutOfRange, "-r", &.{ "-r", comptime rising(constants.ladder_steps_max + 1) });
    try expect_refusal(error.InvalidValue, "-r", &.{ "-r", "2k,1k" });
    try expect_refusal(error.InvalidValue, "-r", &.{ "-r", "1k,1k" });
    try expect_refusal(error.InvalidValue, "-r", &.{ "-r", "1k," });
    try expect_refusal(error.InvalidValue, "-r", &.{ "-r", ",1k" });
    try expect_refusal(error.OutOfRange, "-r", &.{ "-r", "1k,10000001" });
    // Bursts set one rate, which is the run's one step.
    const bursts = try parse(&(.{ "--bursts", "10/1s" } ++ base), &refusal);
    try testing.expectEqualSlices(u64, &.{10}, bursts.rates());
    try expect_refusal(error.BurstAndRate, "", &(.{ "-r", "1k,2k", "--bursts", "5/1ms" } ++ base));
}

test "decision 34: --bound names a percentile and a time, and needs a ladder" {
    var refusal: arguments.Refusal = .{};
    const base = [_][]const u8{ "-r", "1k,2k", "-c", "1", "http://h/" };
    const bound = (try parse(&(.{ "-d", "2s", "--bound", "p99=10ms" } ++ base), &refusal)).bound.?;
    try testing.expectEqual(BoundPercentile.p99, bound.percentile);
    try testing.expectEqual(10 * constants.ns_per_ms, bound.ns);
    inline for (.{ .{ "p50=60s", BoundPercentile.p50, constants.bound_ns_max }, .{ "p90=1us", BoundPercentile.p90, constants.bound_ns_min }, .{ "p99.9=2ms", BoundPercentile.p99_9, 2 * constants.ns_per_ms } }) |entry| {
        const read = (try parse(&(.{ "-d", "2s", "--bound", entry[0] } ++ base), &refusal)).bound.?;
        try testing.expectEqual(entry[1], read.percentile);
        try testing.expectEqual(entry[2], read.ns);
        try testing.expectEqualStrings(entry[0][0..std.mem.indexOfScalar(u8, entry[0], '=').?], read.percentile.name());
    }
    try testing.expectEqual(null, (try parse(&(.{ "-d", "2s" } ++ base), &refusal)).bound);
    try expect_refusal(error.OutOfRange, "--bound", &.{ "--bound", "p99=61s" });
    try expect_refusal(error.OutOfRange, "--bound", &.{ "--bound", "p99=0us" });
    try expect_refusal(error.InvalidValue, "--bound", &.{ "--bound", "p95=1ms" });
    try expect_refusal(error.InvalidValue, "--bound", &.{ "--bound", "p99" });
    try expect_refusal(error.InvalidValue, "--bound", &.{ "--bound", "=1ms" });
    try expect_refusal(error.InvalidValue, "--bound", &.{ "--bound", "p99=10" });
    try expect_refusal(error.Repeated, "--bound", &.{ "--bound", "p99=1ms", "--bound", "p50=1ms" });
    try expect_refusal(error.BoundNeedsLadder, "", &.{ "-r", "1k", "-d", "2s", "-c", "1", "--bound", "p99=1ms", "http://h/" });
}

test "decision 34: a ladder takes no ramp, and its steps run a day at most" {
    var refusal: arguments.Refusal = .{};
    const base = [_][]const u8{ "-r", "1k,2k", "-c", "1", "http://h/" };
    try expect_refusal(error.LadderAndRamp, "", &(.{ "-d", "2s", "--ramp-to", "9k" } ++ base));
    const day = try parse(&(.{ "-d", "43200s" } ++ base), &refusal);
    try testing.expectEqual(43_200, day.seconds);
    try expect_refusal(error.LadderTooLong, "", &(.{ "-d", "43201s" } ++ base));
    // Random instants and a warm-up stand beside a ladder.
    const random = try parse(&(.{ "-d", "2s", "--arrivals", "random", "--warmup", "1s" } ++ base), &refusal);
    try testing.expect(random.random and random.is_ladder() and random.warmup_seconds == 1);
}

test "decision 25: one pattern at most, each with the flags it needs" {
    var refusal: arguments.Refusal = .{};
    const base = [_][]const u8{ "-d", "2s", "-c", "1", "http://h/" };
    const bursts = try parse(&(.{ "--bursts", "100/250ms" } ++ base), &refusal);
    try testing.expectEqual(250_000_000, bursts.burst_period_ns);
    try testing.expectEqual(100, bursts.burst_count);
    // 100 requests each 250 ms are 400 a second.
    try testing.expectEqual(400, bursts.rate);
    const slow = try parse(&(.{ "--bursts", "1/10s" } ++ base), &refusal);
    try testing.expectEqual(1, slow.rate);
    const random = try parse(&(.{ "-r", "50", "--arrivals", "random", "--seed", "7" } ++ base), &refusal);
    try testing.expect(random.random and random.seed.? == 7);
    const unseeded = try parse(&(.{ "-r", "50", "--arrivals", "random" } ++ base), &refusal);
    try testing.expect(unseeded.random and unseeded.seed == null);
    const even = try parse(&(.{ "-r", "50", "--arrivals", "even" } ++ base), &refusal);
    try testing.expect(!even.random and even.burst_count == 0 and even.ramp_to == null);
    const ramp = try parse(&(.{ "-r", "50", "--ramp-to", "900" } ++ base), &refusal);
    try testing.expectEqual(900, ramp.ramp_to.?);
    try expect_refusal(error.BurstAndRate, "", &(.{ "-r", "5", "--bursts", "5/1ms" } ++ base));
    try expect_refusal(error.PatternsConflict, "", &(.{ "-r", "5", "--arrivals", "random", "--ramp-to", "9" } ++ base));
    try expect_refusal(error.PatternsConflict, "", &(.{ "--bursts", "5/1ms", "--arrivals", "random" } ++ base));
    try expect_refusal(error.SeedNeedsRandom, "", &(.{ "-r", "5", "--seed", "7" } ++ base));
    try expect_refusal(error.RampAndWarmup, "", &(.{ "-r", "5", "--ramp-to", "9", "--warmup", "1s" } ++ base));
    try expect_refusal(error.MissingRate, "", &(.{ "--ramp-to", "9" } ++ base));
    try expect_refusal(error.InvalidValue, "--arrivals", &.{ "--arrivals", "poisson" });
    try expect_refusal(error.OutOfRange, "--bursts", &.{ "--bursts", "1/99us" });
    try expect_refusal(error.OutOfRange, "--bursts", &.{ "--bursts", "100001/1s" });
    try expect_refusal(error.Repeated, "--bursts", &.{ "--bursts", "1/1s", "--bursts", "2/1s" });
    // 1,000 each 100 µs is 10,000,000 a second, the most; 1,001 is more.
    const fastest = try parse(&(.{ "--bursts", "1000/100us" } ++ base), &refusal);
    try testing.expectEqual(constants.rate_max, fastest.rate);
    try expect_refusal(error.BurstsTooFast, "", &(.{ "--bursts", "1001/100us" } ++ base));
}
