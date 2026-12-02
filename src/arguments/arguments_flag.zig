//! The flags of the command line (docs/design.md §10): each one's names, whether it takes a
//! value, and what it sets.
const std = @import("std");
const constants = @import("constants.zig");
const arguments = @import("arguments.zig");
const value_module = @import("arguments_value.zig");
const request = @import("arguments_request.zig");

const ParseError = arguments.ParseError;
const Options = arguments.Options;
const Protocol = arguments.Protocol;

/// The flags, and what each takes.
pub const Flag = enum {
    urls_from_file,
    duration,
    warmup,
    burst_delay,
    burst_rate,
    arrivals,
    seed,
    ramp_to,
    rate,
    connections,
    streams,
    timeout,
    method,
    header,
    content_type,
    body,
    body_file,
    http2,
    http_version,
    insecure,
    cacert,
    pin,
    worker_threads,
    cpus,
    output_format,
    color,
    busy_poll,
    progress,
    latency_correction,
    no_tui,
    help,
    version,

    const names = [_]struct { []const u8, Flag }{
        .{ "--urls-from-file", .urls_from_file },
        .{ "-z", .duration },
        .{ "--duration", .duration },
        .{ "--warmup", .warmup },
        .{ "--burst-delay", .burst_delay },
        .{ "--burst-rate", .burst_rate },
        .{ "--arrivals", .arrivals },
        .{ "--seed", .seed },
        .{ "--ramp-to", .ramp_to },
        .{ "-q", .rate },
        .{ "--rate", .rate },
        .{ "-c", .connections },
        .{ "--connections", .connections },
        .{ "-p", .streams },
        .{ "--streams", .streams },
        .{ "-t", .timeout },
        .{ "--timeout", .timeout },
        .{ "-m", .method },
        .{ "--method", .method },
        .{ "-H", .header },
        .{ "--header", .header },
        .{ "-T", .content_type },
        .{ "--content-type", .content_type },
        .{ "-d", .body },
        .{ "--data", .body },
        .{ "-D", .body_file },
        .{ "--data-file", .body_file },
        .{ "--http2", .http2 },
        .{ "--http-version", .http_version },
        .{ "--insecure", .insecure },
        .{ "--cacert", .cacert },
        .{ "--pin", .pin },
        .{ "--worker-threads", .worker_threads },
        .{ "--cpus", .cpus },
        .{ "--output-format", .output_format },
        .{ "--color", .color },
        .{ "--busy-poll", .busy_poll },
        .{ "--progress", .progress },
        .{ "--latency-correction", .latency_correction },
        .{ "--no-tui", .no_tui },
        .{ "--help", .help },
        .{ "-h", .help },
        .{ "--version", .version },
        .{ "-V", .version },
    };

    pub fn named(text: []const u8) ?Flag {
        for (names) |entry| {
            if (std.mem.eql(u8, entry[0], text)) return entry[1];
        }
        return null;
    }

    pub fn takes_value(flag: Flag) bool {
        return switch (flag) {
            .urls_from_file, .duration, .warmup, .rate, .connections, .streams, .http_version => true,
            .cacert, .pin, .worker_threads, .cpus, .output_format, .color => true,
            .method, .header, .content_type, .body, .body_file => true,
            .burst_delay, .burst_rate, .arrivals, .seed, .ramp_to, .timeout => true,
            .http2, .insecure, .busy_poll, .progress, .latency_correction, .no_tui, .help, .version => false,
        };
    }
};

/// What a parse has seen so far, beside the options: each flag given, and each protocol named.
pub const Seen = struct {
    flags: std.EnumSet(Flag) = .initEmpty(),
    http2: bool = false,
    http_version: ?Protocol = null,
};

pub fn apply(options: *Options, seen: *Seen, flag: Flag, value: []const u8) ParseError!void {
    switch (flag) {
        .urls_from_file => options.urls_file = try value_module.non_empty(value),
        .cacert => options.cacert = try value_module.non_empty(value),
        .duration => options.seconds = try value_module.whole_seconds_of(value, constants.seconds_max),
        .warmup => options.warmup_seconds = try value_module.whole_seconds_of(value, constants.warmup_seconds_max),
        .rate => options.rate = try value_module.rate_of(value, constants.rate_max),
        .connections => options.connections = try value_module.number(u32, value, constants.connections_max),
        .streams => options.streams = try value_module.number(u16, value, constants.streams_max),
        .worker_threads => options.worker_threads = try value_module.number(u32, value, constants.workers_max),
        .http2 => seen.http2 = true,
        .http_version => seen.http_version = try value_module.protocol_of(value),
        .pin => try value_module.add_pin(options, value),
        .burst_delay => options.burst_period_ns = try value_module.duration_ns_of(value, constants.burst_period_ns_min, constants.burst_period_ns_max),
        .burst_rate => options.burst_count = try value_module.number(u64, value, constants.burst_requests_max),
        .arrivals => options.random = try value_module.random_of(value),
        .seed => options.seed = try value_module.seed_of(value),
        .ramp_to => options.ramp_to = try value_module.rate_of(value, constants.rate_max),
        .timeout => options.timeout_ns = try value_module.duration_ns_of(value, constants.timeout_ns_min, constants.timeout_ns_max),
        .method => options.method = try request.method_of(value),
        .header => try request.add_header(options, value),
        .content_type => try request.add_content_type(options, value),
        // A body may be empty: `-d ""` is a POST with no content.
        .body => options.body = value,
        .body_file => options.body_file = try value_module.non_empty(value),
        .cpus => try value_module.add_cores(options, value),
        .output_format => options.output_format = try value_module.format_of(value),
        .color => options.color = try value_module.color_of(value),
        .insecure => options.insecure = true,
        .busy_poll => options.busy_poll = true,
        .progress => options.progress = true,
        .no_tui => options.no_tui = true,
        .help => options.help = true,
        .version => options.version = true,
        // Accepted: paila always times from the plan.
        .latency_correction => {},
    }
}

/// The protocol that `--http2` and `--http-version` name together: h11 with neither.
pub fn protocol_chosen(seen: *const Seen) ParseError!Protocol {
    const version = seen.http_version orelse return if (seen.http2) .h2 else .h11;
    if (seen.http2 and version != .h2) return error.ConflictingProtocols;
    return version;
}

const testing = std.testing;

test "decision 29: --color takes auto, always or never, and --no-tui is kept" {
    var refusal: arguments.Refusal = .{};
    const least = [_][]const u8{ "-q", "1", "-z", "1s", "-c", "1", "http://127.0.0.1:8080/" };
    const plain = try arguments.parse(&least, &refusal);
    try testing.expectEqual(arguments.Color.auto, plain.color);
    try testing.expect(!plain.no_tui);
    inline for (.{ .{ "always", arguments.Color.always }, .{ "never", arguments.Color.never }, .{ "auto", arguments.Color.auto } }) |entry| {
        const options = try arguments.parse(&(least ++ .{ "--color", entry[0], "--no-tui" }), &refusal);
        try testing.expectEqual(entry[1], options.color);
        try testing.expect(options.no_tui);
    }
    try testing.expectError(error.InvalidValue, arguments.parse(&(least ++ .{ "--color", "yes" }), &refusal));
    try testing.expectEqualStrings("auto, always or never", arguments.form(.color));
}
