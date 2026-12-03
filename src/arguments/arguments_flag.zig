//! The flags of the command line (docs/design.md §10): each one's names, whether it takes a
//! value, and what it sets.
const std = @import("std");
const constants = @import("constants.zig");
const arguments = @import("arguments.zig");
const value_module = @import("arguments_value.zig");
const request = @import("arguments_request.zig");
const plan_module = @import("arguments_plan.zig");

const ParseError = arguments.ParseError;
const Options = arguments.Options;
const Protocol = arguments.Protocol;

/// The flags, and what each takes.
pub const Flag = enum {
    urls,
    duration,
    warmup,
    bursts,
    arrivals,
    seed,
    ramp_to,
    rate,
    bound,
    connections,
    streams,
    timeout,
    method,
    header,
    content_type,
    body,
    body_file,
    grpc,
    http_version,
    pin_only,
    cacert,
    pin,
    workers,
    cpus,
    format,
    color,
    busy_poll,
    progress,
    help,
    version,

    /// paila's own names (decision 30): a short letter says its word, and `-X` and `-H` are
    /// curl's.
    const names = [_]struct { []const u8, Flag }{
        .{ "--urls", .urls },
        .{ "-d", .duration },
        .{ "--duration", .duration },
        .{ "--warmup", .warmup },
        .{ "--bursts", .bursts },
        .{ "--arrivals", .arrivals },
        .{ "--seed", .seed },
        .{ "--ramp-to", .ramp_to },
        .{ "-r", .rate },
        .{ "--rate", .rate },
        .{ "--bound", .bound },
        .{ "-c", .connections },
        .{ "--connections", .connections },
        .{ "-s", .streams },
        .{ "--streams", .streams },
        .{ "-t", .timeout },
        .{ "--timeout", .timeout },
        .{ "-X", .method },
        .{ "--method", .method },
        .{ "-H", .header },
        .{ "--header", .header },
        .{ "--content-type", .content_type },
        .{ "--body", .body },
        .{ "--body-file", .body_file },
        .{ "--grpc", .grpc },
        .{ "--http-version", .http_version },
        .{ "--pin-only", .pin_only },
        .{ "--cacert", .cacert },
        .{ "--pin", .pin },
        .{ "--workers", .workers },
        .{ "--cpus", .cpus },
        .{ "--format", .format },
        .{ "--color", .color },
        .{ "--busy-poll", .busy_poll },
        .{ "--progress", .progress },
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
            .urls, .duration, .warmup, .rate, .connections, .streams, .http_version => true,
            .cacert, .pin, .workers, .cpus, .format, .color, .progress => true,
            .method, .header, .content_type, .body, .body_file => true,
            .bursts, .arrivals, .seed, .ramp_to, .timeout, .bound => true,
            .pin_only, .busy_poll, .grpc, .help, .version => false,
        };
    }
};

/// What a parse has seen so far, beside the options: each flag given, and each protocol named.
pub const Seen = struct {
    flags: std.EnumSet(Flag) = .initEmpty(),
    http_version: ?Protocol = null,
};

pub fn apply(options: *Options, seen: *Seen, flag: Flag, value: []const u8) ParseError!void {
    switch (flag) {
        .urls => options.urls_file = try value_module.non_empty(value),
        .cacert => options.cacert = try value_module.non_empty(value),
        .duration => options.seconds = try value_module.whole_seconds_of(value, constants.seconds_max),
        .warmup => options.warmup_seconds = try value_module.whole_seconds_of(value, constants.warmup_seconds_max),
        .rate => try plan_module.rates_of(options, value),
        .bound => options.bound = try plan_module.bound_of(value),
        .connections => options.connections = try value_module.number(u32, value, constants.connections_max),
        .streams => options.streams = try value_module.number(u16, value, constants.streams_max),
        .workers => options.workers = try value_module.number(u32, value, constants.workers_max),
        .http_version => seen.http_version = try value_module.protocol_of(value),
        .pin => try value_module.add_pin(options, value),
        .bursts => try value_module.bursts_of(options, value),
        .arrivals => options.random = try value_module.random_of(value),
        .seed => options.seed = try value_module.seed_of(value),
        .ramp_to => options.ramp_to = try value_module.rate_of(value, constants.rate_max),
        .timeout => options.timeout_ns = try value_module.duration_ns_of(value, constants.timeout_ns_min, constants.timeout_ns_max),
        .method => options.method = try request.method_of(value),
        .header => try request.add_header(options, value),
        .content_type => try request.add_content_type(options, value),
        // A body may be empty: `--body ""` is a POST with no content.
        .body => options.body = value,
        .body_file => options.body_file = try value_module.non_empty(value),
        .cpus => try value_module.add_cores(options, value),
        .format => options.format = try value_module.format_of(value),
        .color => options.color = try value_module.color_of(value),
        .progress => options.progress = try value_module.progress_of(value),
        .pin_only => options.pin_only = true,
        .grpc => options.grpc = true,
        .busy_poll => options.busy_poll = true,
        .help => options.help = true,
        .version => options.version = true,
    }
}

/// The protocol that `--http-version` names. With none, h11, or h2 for `--grpc`, since gRPC runs
/// over HTTP/2 (gRPC's "gRPC over HTTP2", "Outline").
pub fn protocol_chosen(seen: *const Seen, grpc: bool) Protocol {
    return seen.http_version orelse if (grpc) .h2 else .h11;
}

const testing = std.testing;

test "decision 30: --color takes auto, always or never, and --progress live, lines or none" {
    var refusal: arguments.Refusal = .{};
    const least = [_][]const u8{ "-r", "1", "-d", "1s", "-c", "1", "http://127.0.0.1:8080/" };
    const plain = try arguments.parse(&least, &refusal);
    try testing.expectEqual(arguments.Color.auto, plain.color);
    try testing.expectEqual(null, plain.progress);
    inline for (.{ .{ "always", arguments.Color.always }, .{ "never", arguments.Color.never }, .{ "auto", arguments.Color.auto } }) |entry| {
        const options = try arguments.parse(&(least ++ .{ "--color", entry[0], "--progress", "lines" }), &refusal);
        try testing.expectEqual(entry[1], options.color);
        try testing.expectEqual(arguments.Progress.lines, options.progress.?);
    }
    const live = try arguments.parse(&(least ++ .{ "--progress", "live" }), &refusal);
    try testing.expectEqual(arguments.Progress.live, live.progress.?);
    const none = try arguments.parse(&(least ++ .{ "--progress", "none" }), &refusal);
    try testing.expectEqual(arguments.Progress.none, none.progress.?);
    try testing.expectError(error.InvalidValue, arguments.parse(&(least ++ .{ "--color", "yes" }), &refusal));
    try testing.expectError(error.InvalidValue, arguments.parse(&(least ++ .{ "--progress", "on" }), &refusal));
    try testing.expectError(error.MissingValue, arguments.parse(&(least ++ .{"--progress"}), &refusal));
    try testing.expectEqualStrings("auto, always or never", arguments.form(.color));
    try testing.expectEqualStrings("live, lines or none", arguments.form(.progress));
}

test "decision 30: oha's names are gone" {
    var refusal: arguments.Refusal = .{};
    const least = [_][]const u8{ "-r", "1", "-d", "1s", "-c", "1", "http://127.0.0.1:8080/" };
    const gone = [_][]const u8{ "-q", "-z", "-p", "-m", "-T", "-D", "--data", "--data-file", "--urls-from-file", "--burst-delay", "--burst-rate", "--insecure", "--worker-threads", "--output-format", "--no-tui" };
    for (gone) |name| {
        try testing.expectError(error.UnknownFlag, arguments.parse(&(least ++ .{ name, "1" }), &refusal));
        try testing.expectEqualStrings(name, refusal.argument);
    }
}
