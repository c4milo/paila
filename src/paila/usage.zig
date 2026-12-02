//! What `paila --help` prints (docs/design.md §10).

pub const text =
    \\paila: a fixed-rate HTTP load generator on colibri and Rotor
    \\
    \\  paila -q <rate> -z <seconds>s -c <connections> [flags] <url>
    \\  paila -q <rate> -z <seconds>s -c <connections> [flags] --urls-from-file <file>
    \\  paila --burst-delay <time> --burst-rate <n> -z <seconds>s -c <connections> [flags] <url>
    \\
    \\Request i is planned at start + i / rate, and each latency counts from that instant.
    \\
    \\  -q <rate>               the requests a second, for all workers together
    \\  -z <n>s                 the seconds of the plan, a day at most
    \\  --warmup <n>s           seconds before them, whose requests count in no number
    \\  --burst-delay <time>    with --burst-rate <n>: n requests at one instant, each time;
    \\                          a time is a number and us, ms, s, m or h; no -q beside them
    \\  --arrivals random       gaps drawn at random from --seed <n>, 1 with none
    \\  --ramp-to <rate>        the rate at the end: it changes in a line from -q
    \\  -c <connections>        the connections
    \\  -t <time>               end a request this long after its send: 1ms to 1h
    \\  -p <requests>           the requests of each connection at once: the streams of h2 or
    \\                          h3, or the depth of an h11 pipeline; 16 at most
    \\  --urls-from-file <file> one URL a line, each of one scheme, host and port
    \\  -m <method>             the method: GET, or POST with a body
    \\  -H "<name>: <value>"    a header of each request; it may repeat, 16 at most
    \\  -T <type>               the header content-type
    \\  -d <body>, -D <file>    the body of each request, as given or from a file of 1 MiB
    \\  --http2                 h2
    \\  --http-version <v>      1.1, 2 or 3
    \\  --cacert <file>         a PEM bundle in place of the system's trust store
    \\  --pin <sha256>          the SHA-256 of a server key's SubjectPublicKeyInfo, in hex
    \\  --insecure              judge no chain, date or name: trust the pinned keys alone
    \\  --worker-threads <n>    the workers asked for; one a core at most
    \\  --cpus <list>           the core of each worker, as 2,3 or 2-5; no --worker-threads
    \\  --output-format <f>     text or json
    \\  --progress              one line a second to stderr
    \\  --latency-correction    accepted: paila always times from the plan
    \\  --no-tui                accepted: paila has no live terminal UI
    \\  -h, --help              this text
    \\  -V, --version           the version
    \\
    \\An https URL is checked against the system's trust store, or the bundle of --cacert. h3
    \\needs an https URL.
    \\
;
