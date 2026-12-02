# paila

A fixed-rate HTTP load generator in Zig 0.16, on [colibri](https://github.com/c4milo/colibri) and
[Rotor](https://github.com/c4milo/rotor), for the latency benchmark of colibri.

Request `i` is planned at `start + i / rate`. Each latency counts from that planned instant, so a
stall of the server or of the tool shows in the latency of each request planned in it. The output
says whether the tool or the server was the limit.

```sh
zig build -Drelease
zig-out/bin/paila -r 20000 -d 5s -c 16 http://127.0.0.1:8080/
zig-out/bin/paila -r 20000 -d 5s -c 16 --format json --urls urls.txt
```

It speaks h11 and h2, in cleartext and over TLS, and h3: `--http-version 2` for h2,
`--http-version 3` for h3, and `-s <requests>` for the streams of a connection or the depth of
an h11 pipeline. `--grpc` sends each request as a gRPC call and counts each response's
`grpc-status`. An `https` URL is checked against the system's trust store, or the bundle of
`--cacert`. The runs on the judge of colibri's benchmark are steps 9 and 10 of the build plan.

[docs/design.md](docs/design.md) holds the design and the plan, and
[docs/decisions.md](docs/decisions.md) holds each decision with what it beat.
