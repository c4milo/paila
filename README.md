# paila

A fixed-rate HTTP load generator in Zig 0.16, on [colibri](https://github.com/c4milo/colibri) and
[Rotor](https://github.com/c4milo/rotor), for the latency benchmark of colibri.

Request `i` is planned at `start + i / rate`. Each latency counts from that planned instant, so a
stall of the server or of the tool shows in the latency of each request planned in it. The output
says whether the tool or the server was the limit.

```sh
zig build -Drelease
zig-out/bin/paila -q 20000 -z 5s -c 16 http://127.0.0.1:8080/
zig-out/bin/paila -q 20000 -z 5s -c 16 --output-format json --urls-from-file urls.txt
```

It is being built. It speaks h11 and h2 today, in cleartext and over TLS, with `--http2` for h2
and `-p <requests>` for the streams of a connection or the depth of an h11 pipeline. An `https`
URL is checked against the system's trust store, or the bundle of `--cacert`. h3 is step 8 of
the build plan. [docs/design.md](docs/design.md) holds the
design and the plan, and [docs/decisions.md](docs/decisions.md) holds each decision with what it
beat.
