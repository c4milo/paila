//! What the program prints for a refused command line (docs/design.md §10, decision 27): a
//! sentence for each error, and the form that each flag's value takes, with its limits. A
//! person reads the form beside a refused value, so a number past its limit names the limit.
const std = @import("std");
const arguments = @import("arguments.zig");
const flag_module = @import("arguments_flag.zig");

const ParseError = arguments.ParseError;
const Flag = flag_module.Flag;

/// The sentence the program prints for `err`.
pub fn message(err: ParseError) []const u8 {
    return switch (err) {
        error.UnknownFlag => "unknown flag",
        error.MissingValue => "the flag needs a value",
        error.InvalidValue => "the value is not of the flag's form",
        error.OutOfRange => "the value is outside the flag's limits",
        error.Repeated => "the flag is given twice",
        error.TooManyPins => "more --pin arguments than a run holds: 8",
        error.MissingRate => "-r <requests a second> is required",
        error.MissingSeconds => "-d <time> is required",
        error.MissingConnections => "-c <connections> is required",
        error.MissingUrl => "a URL or --urls <file> is required",
        error.UrlAndFile => "give a URL or --urls, not both",
        error.ManyUrls => "give one URL; --urls reads more than one",
        error.PinOnlyNeedsPin => "--pin-only trusts the pinned keys alone, so it needs --pin <sha256>. To read a key's SHA-256: " ++ pin_command,
        error.CpusAndWorkers => "--cpus names a core for each worker, so give no --workers beside it",
        error.InvalidMethod => "a method is a token of 32 bytes at most, and not CONNECT",
        error.InvalidHeader => "a header is 'name: value': the name a token of 64 bytes at most, the value with no control byte",
        error.ReservedHeader => "the client writes this header itself",
        error.TooManyHeaders => "more headers than a run holds: 16",
        error.BodyAndFile => "give --body <text> or --body-file <file>, not both",
        error.BurstAndRate => "bursts set the rate, so give no -r beside them",
        error.PatternsConflict => "give one of bursts, --arrivals random and --ramp-to",
        error.SeedNeedsRandom => "--seed is the seed of --arrivals random",
        error.RampAndWarmup => "a ramp starts at its first rate, so give no --warmup beside it",
        error.BurstsTooFast => "the bursts send more than 10,000,000 requests a second",
        error.RateUnderOne => "a rate is 1 request a second or more; for 1 each 2 s, give --bursts 1/2s",
        error.WholeSeconds => "the plan's rows are seconds, so its time is whole seconds",
        error.GrpcOverH11 => "gRPC runs over h2 or h3: give --http-version 2 or 3, or none",
        error.StreamsOverH11 => "an h11 connection sends 16 requests at most before a response: give -s 16 or less, or --http-version 2 or 3",
        error.GrpcMethod => "a gRPC call is a POST",
        error.GrpcContentType => "a gRPC call's content type starts with application/grpc",
        error.BoundNeedsLadder => "--bound judges each step of a ladder, so give -r a list of rates: 10k,20k,40k",
        error.LadderAndRamp => "a ladder holds each rate for its step, so give no --ramp-to beside it",
        error.LadderTooLong => "the steps of the ladder together run more than a day",
    };
}

/// The command that prints the SHA-256 of a server key's SubjectPublicKeyInfo, which `--pin`
/// takes, with OpenSSL.
const pin_command = "openssl s_client -connect <host>:<port> </dev/null | openssl x509 -pubkey -noout | " ++
    "openssl pkey -pubin -outform der | openssl dgst -sha256";

/// The form of `flag`'s value and its limits, which the program prints beside a value that it
/// refused, or "" for a flag whose message says it all.
pub fn form(flag: Flag) []const u8 {
    return switch (flag) {
        .rate => "a whole rate from 1 to 10,000,000, with k or M for thousands or millions: 40000, 40k, 1.5M; or a ladder of 2 to 32 rates, each higher than the one before: 10k,20k,40k",
        .ramp_to => "a whole rate from 1 to 10,000,000, with k or M for thousands or millions: 40000, 40k, 1.5M",
        .bound => "p50, p90, p99 or p99.9, an equals sign, and a time from 1us to 60s: p99=10ms",
        .duration => "a time of whole seconds from 1 s to a day: 30, 30s, 10m, 2h",
        .warmup => "a time of whole seconds up to 10 minutes: 5, 5s, 2m",
        .timeout => "a time from 1ms to 1h: 500ms, 2s",
        .bursts => "requests from 1 to 100,000, a slash, and a time from 100us to 1h: 100/250ms, 1/2s",
        .connections => "a whole number from 1 to 1,024",
        .streams => "a whole number from 1 to 100, and to 16 over h11",
        .workers => "a whole number from 1 to 64",
        .seed => "a whole number from 0 to 18,446,744,073,709,551,615",
        .cpus => "core numbers and ranges, from 0 to 1,023, one worker each: 2,3 or 2-5",
        .pin => "64 hex digits",
        .http_version => "1.1, 2 or 3",
        .format => "text or json",
        .progress => "live, lines or none",
        .color => "auto, always or never",
        .arrivals => "even or random",
        else => "",
    };
}

const testing = std.testing;

test "each error has a sentence of its own" {
    const errors = @typeInfo(ParseError).error_set.?;
    inline for (errors, 0..) |first, index| {
        const text = message(@field(ParseError, first.name));
        try testing.expect(text.len > 0);
        inline for (errors[index + 1 ..]) |second| {
            try testing.expect(!std.mem.eql(u8, text, message(@field(ParseError, second.name))));
        }
    }
}

test "decision 27: each flag that takes a number or a time names its form and its limits" {
    for ([_]Flag{ .rate, .ramp_to, .bound, .duration, .warmup, .bursts, .timeout, .connections, .streams, .workers, .seed, .cpus }) |flag| {
        try testing.expect(form(flag).len > 0);
    }
    try testing.expect(std.mem.find(u8, form(.connections), "1,024") != null);
    try testing.expect(std.mem.find(u8, form(.streams), "100") != null);
    try testing.expectEqualStrings("", form(.help));
}
