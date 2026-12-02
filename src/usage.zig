//! What `paila --help` prints (docs/design.md §10).

pub const text =
    \\paila: an open-loop HTTP load generator on colibri and Rotor
    \\
    \\  paila -r <rate> -d <time> -c <connections> [flags] <url>
    \\  paila -r <rate> -d <time> -c <connections> [flags] --urls <file>
    \\  paila --bursts <n>/<time> -d <time> -c <connections> [flags] <url>
    \\
    \\Request i is planned at start + i / rate, and each latency counts from that instant.
    \\A rate is a whole number, or one with k or M: 40000, 40k, 1.5M. A time is a number and
    \\us, ms, s, m or h; -d and --warmup take whole seconds, and a bare number is seconds.
    \\
    \\The plan
    \\  -r, --rate <rate>          the requests a second, for all workers together
    \\  -d, --duration <time>      the time of the plan, a day at most
    \\  --warmup <time>            time before it, whose requests count in no number
    \\  --bursts <n>/<time>        n requests at one instant, each time: 100/250ms; no -r
    \\                             beside it
    \\  --arrivals random          gaps drawn at random from --seed <n>, 1 with none
    \\  --ramp-to <rate>           the rate at the end: it changes in a line from -r
    \\
    \\The connections
    \\  -c, --connections <n>      the connections, 1,024 at most
    \\  -s, --streams <n>          the requests of each connection at once: the streams of h2
    \\                             or h3, or the depth of an h11 pipeline; 16 at most
    \\  -t, --timeout <time>       end a request this long after its send: 1ms to 1h
    \\  --http-version <v>         1.1, 2 or 3
    \\
    \\The requests
    \\  --urls <file>              one URL a line, each of one scheme, host and port
    \\  -X, --method <method>      the method: GET, or POST with a body
    \\  -H, --header "<n>: <v>"    a header of each request; it may repeat, 16 at most
    \\  --content-type <type>      the header content-type
    \\  --body <text>              the body of each request
    \\  --body-file <file>         the body of each request, from a file of 1 MiB at most
    \\  --grpc                     each request is a gRPC call over h2 or h3, whose message is
    \\                             the body; each response's grpc-status counts
    \\
    \\The trust
    \\  --cacert <file>            a PEM bundle in place of the system's trust store
    \\  --pin <sha256>             the SHA-256 of a server key's SubjectPublicKeyInfo, in hex
    \\  --pin-only                 judge no chain, date or name: trust the pinned keys alone
    \\
    \\The workers and the output
    \\  --workers <n>              the workers asked for; one a core at most
    \\  --cpus <list>              the core of each worker, as 2,3 or 2-5; no --workers
    \\  --format <f>               text or json
    \\  --busy-poll                the workers never sleep: each reads a response when it
    \\                             lands, and holds its core
    \\  --color <when>             auto, always or never: auto colors a terminal, unless
    \\                             NO_COLOR is set
    \\  --progress <form>          live: one line redrawn in a terminal, the default there;
    \\                             lines: one line a second; none; each to stderr
    \\  -h, --help                 this text
    \\  -V, --version              the version
    \\
    \\An https URL is checked against the system's trust store, or the bundle of --cacert. h3
    \\needs an https URL.
    \\
    \\Exit status: 0 when the plan ran, 1 when it could not start, 2 for a wrong argument, and
    \\3 when it ran and no request got a response.
    \\
;
