"""The chapters of the walkthrough: each one's title, its seconds on screen, the captions it shows
and the marks its scene times its pictures by. The words on screen are all here, but the labels
of the charts, which composition/ draws beside the data.

A caption is [seconds into the chapter, text]. In a caption, {stall} is the stall of the server
that the stall chapter runs, from its command. A word in `backticks` shows as code.
"""

CHAPTERS = [
    {"id": "title", "duration": 6.5},
    {
        "id": "plan",
        "number": "01",
        "title": "The plan",
        "duration": 15.5,
        "marks": {"stall": 5.5, "focus": 9.5, "brackets": 11.8},
        "captions": [
            [0.0, "paila plans request i at `start + i / rate`. Each latency counts from that instant."],
            [5.5, "The server stops for {stall}. paila moves no planned instant."],
            [9.5, "A request planned in the stall finds no free connection. It waits, and paila sends it late."],
            [11.8, "paila counts the latency from the plan. A count from the send sees the last part alone."],
        ],
    },
    {
        "id": "first",
        "number": "02",
        "title": "A first run",
        "duration": 20.5,
        "marks": {"notes": 8.2, "note": 1.6},
        "captions": [
            [0.0, "Start the test server. Then give paila a rate, a time and the connections."],
            [3.4, "In a terminal, `--progress live` draws one live line. `--progress lines` prints one plain line a second."],
            [8.2, "In a terminal the report is in color: what came back, and four times for each request."],
            [16.2, "The verdict's badge names the side that was the limit, and two bars show its shares."],
        ],
    },
    {
        "id": "stall",
        "number": "03",
        "title": "A server that stalls",
        "duration": 31.5,
        "marks": {"warmup": 5.0, "compare": 7.6, "charts": 11.5, "histogram": 18.5, "spectrum": 25.0},
        "captions": [
            [0.0, "This server stops for {stall} once each second. `--warmup 1s` runs one second first."],
            [7.6, "From the plan, the p99 holds the stall. From the send, the stall does not show."],
            [11.5, "The same command with `--format json`. Each row of `perSecond` is one planned second."],
            [15.0, "Each row holds one stall. The requests planned in it wait for its end."],
            [18.5, "The latency histogram. The requests planned in a stall make the shelf on the right."],
            [25.0, "From the plan beside from the send: the gap is the wait before each send."],
        ],
    },
    {
        "id": "limit",
        "number": "04",
        "title": "Which side was the limit",
        "duration": 16.0,
        "marks": {"cards": 1.0, "card": 1.3},
        "captions": [
            [0.0, "The verdict reads two shares. A share that reaches its limit names a side."],
            [5.0, "`late`: the tool's own sends that left late. `waited`: the requests that found no free stream or connection."],
            [10.5, "Each verdict comes with both shares, so a reader can apply a stricter rule."],
        ],
    },
    {
        "id": "patterns",
        "number": "05",
        "title": "Four patterns of arrival",
        "duration": 16.0,
        "marks": {"sweep": 1.4, "sweep_end": 7.6},
        "captions": [
            [0.0, "Four patterns place the planned instants. Each one is a function of the command line."],
            [5.5, "Bursts plan many requests at one instant. A ramp changes the rate in a line."],
            [10.5, "Random gaps come from a seed. One seed and one count of workers plan the same instants."],
        ],
    },
    {
        "id": "request",
        "number": "06",
        "title": "Method, headers and body",
        "duration": 10.0,
        "marks": {"request": 4.0, "status": 6.0},
        "captions": [
            [0.0, "`-X`, `--header`, `--content-type` and `--body` set what each request carries."],
            [5.0, "The test route answers 200 only to this header, this type and this body."],
        ],
    },
    {
        "id": "protocols",
        "number": "07",
        "title": "h11, h2, h2 over TLS, and h3",
        "duration": 14.0,
        "marks": {"terminals": 1.0, "terminal": 1.0, "proof": 6.8},
        "captions": [
            [0.0, "`--http-version` chooses the protocol: 1.1, 2 or 3. `--cacert` names the CA of the server's chain."],
            [6.5, "Each route answers 200 to its own version alone. So each status 200 shows the version."],
        ],
    },
    {
        "id": "grpc",
        "number": "08",
        "title": "gRPC calls",
        "duration": 14.0,
        "marks": {"lights": 6.5, "light": 1.4},
        "captions": [
            [0.0, "`--grpc` sends each request as a gRPC call over h2. `--body` is its message, and paila frames it."],
            [6.5, "A gRPC server answers 200 and puts the call's status in `grpc-status`. paila counts each one."],
        ],
    },
    {
        "id": "placed",
        "number": "09",
        "title": "Where the workers run",
        "duration": 11.0,
        "marks": {"record": 3.2, "cores": 4.0},
        "captions": [
            [0.0, "`--cpus` holds each worker to one core of its list."],
            [5.0, "The JSON records how the run was made: the build, the arguments, the system, the CPU and the cores."],
        ],
    },
    {
        "id": "busy",
        "number": "10",
        "title": "A worker that never sleeps",
        "duration": 16.0,
        "marks": {"lights": 5.2, "light": 2.9},
        "captions": [
            [0.0, "A worker ends its sleep a little before each planned send, and polls until the send."],
            [5.2, "So its own lateness stays small. `--busy-poll` keeps each worker from any sleep at all."],
            [8.1, "Then each worker reads each response when it lands, and the latency falls."],
            [11.0, "The cost is a full core for each worker. Hold the server on cores apart from them."],
        ],
    },
    {
        "id": "answer",
        "number": "11",
        "title": "When no answer comes",
        "duration": 20.0,
        "marks": {"notes": 4.4, "note": 2.3, "cases": 9.6, "case": 1.4, "exits": 15.4},
        "captions": [
            [0.0, "`-t` gives each request a time after its send. A request with no response by then fails."],
            [4.4, "The report names each cause, and counts the connections that the clients opened."],
            [9.6, "A wrong value names the flag's limits. A plan that cannot start names the cause."],
            [14.8, "The exit status says how the run ended: 3 means that no request got a response."],
        ],
    },
    {"id": "outro", "duration": 8.0},
]

# The seconds over which one chapter fades into the next.
FADE_S = 0.5


def timed():
    """The chapters, each with the second it starts at, and the length of the whole video."""
    at = 0.0
    chapters = []
    for chapter in CHAPTERS:
        chapters.append(dict(chapter, start=round(at, 3)))
        at += chapter["duration"]
    return chapters, round(at, 3)
