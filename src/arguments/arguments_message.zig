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
        error.ConflictingProtocols => "--http2 and --http-version name two protocols",
        error.TooManyPins => "more --pin arguments than a run holds: 8",
        error.MissingRate => "-q <requests a second> is required",
        error.MissingSeconds => "-z <time> is required",
        error.MissingConnections => "-c <connections> is required",
        error.MissingUrl => "a URL or --urls-from-file <file> is required",
        error.UrlAndFile => "give a URL or --urls-from-file, not both",
        error.ManyUrls => "give one URL; --urls-from-file reads more than one",
        error.InsecureNeedsPin => "--insecure trusts the pinned keys alone, so it needs --pin <sha256>. To read a key's SHA-256: " ++ pin_command,
        error.CpusAndWorkerThreads => "--cpus names a core for each worker, so give no --worker-threads beside it",
        error.InvalidMethod => "a method is a token of 32 bytes at most, and not CONNECT",
        error.InvalidHeader => "a header is 'name: value': the name a token of 64 bytes at most, the value with no control byte",
        error.ReservedHeader => "the client writes this header itself",
        error.TooManyHeaders => "more headers than a run holds: 16",
        error.BodyAndFile => "give -d <body> or -D <file>, not both",
        error.BurstNeedsBoth => "--burst-delay <time> and --burst-rate <requests> go together",
        error.BurstAndRate => "bursts set the rate, so give no -q beside them",
        error.PatternsConflict => "give one of bursts, --arrivals random and --ramp-to",
        error.SeedNeedsRandom => "--seed is the seed of --arrivals random",
        error.RampAndWarmup => "a ramp starts at its first rate, so give no --warmup beside it",
        error.BurstsTooFast => "the bursts send more than 10,000,000 requests a second",
        error.RateUnderOne => "a rate is 1 request a second or more; for 1 each 2 s, give --burst-delay 2s --burst-rate 1",
        error.WholeSeconds => "the plan's rows are seconds, so its time is whole seconds",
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
        .rate, .ramp_to => "a whole rate from 1 to 10,000,000, with k or M for thousands or millions: 40000, 40k, 1.5M",
        .duration => "a time of whole seconds from 1 s to a day: 30, 30s, 10m, 2h",
        .warmup => "a time of whole seconds up to 10 minutes: 5, 5s, 2m",
        .burst_delay => "a time from 100us to 1h: 250ms, 2s",
        .timeout => "a time from 1ms to 1h: 500ms, 2s",
        .burst_rate => "a whole number from 1 to 100,000",
        .connections => "a whole number from 1 to 1,024",
        .streams => "a whole number from 1 to 16",
        .worker_threads => "a whole number from 1 to 64",
        .seed => "a whole number from 0 to 18,446,744,073,709,551,615",
        .cpus => "core numbers and ranges, from 0 to 1,023, one worker each: 2,3 or 2-5",
        .pin => "64 hex digits",
        .http_version => "1.1, 2 or 3",
        .output_format => "text or json",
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
    for ([_]Flag{ .rate, .ramp_to, .duration, .warmup, .burst_delay, .timeout, .burst_rate, .connections, .streams, .worker_threads, .seed, .cpus }) |flag| {
        try testing.expect(form(flag).len > 0);
    }
    try testing.expect(std.mem.find(u8, form(.connections), "1,024") != null);
    try testing.expect(std.mem.find(u8, form(.streams), "16") != null);
    try testing.expectEqualStrings("", form(.help));
}
