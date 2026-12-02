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
        "duration": 17.0,
        "marks": {"stall": 6.0, "focus": 10.5, "brackets": 13.0},
        "captions": [
            [0.0, "paila plans request i at `start + i / rate`. Each latency counts from that instant."],
            [6.0, "The server stops for {stall}. paila moves no planned instant."],
            [10.5, "A request planned in the stall finds no free connection. It waits, and paila sends it late."],
            [13.0, "paila counts the latency from the plan. A count from the send sees the last part alone."],
        ],
    },
    {
        "id": "first",
        "number": "02",
        "title": "A first run",
        "duration": 19.0,
        "marks": {"notes": 6.6, "note": 1.55},
        "captions": [
            [0.0, "Start the test server. Then give paila a rate, a time and the connections."],
            [6.6, "The report gives the plan, what came back, and four times for each request."],
            [15.6, "The last lines name the side that was the limit, and the machine of the run."],
        ],
    },
    {
        "id": "stall",
        "number": "03",
        "title": "A server that stalls",
        "duration": 35.0,
        "marks": {"warmup": 5.2, "compare": 8.0, "charts": 12.5, "histogram": 20.5, "spectrum": 27.5},
        "captions": [
            [0.0, "This server stops for {stall} once each second. `--warmup 1s` runs one second first."],
            [8.0, "From the plan, the p99 holds the stall. From the send, the stall does not show."],
            [12.5, "The same command with `--output-format json`. Each row of `perSecond` is one planned second."],
            [16.5, "Each row holds one stall. The requests planned in it wait for its end."],
            [20.5, "The latency histogram. The requests planned in a stall make the shelf on the right."],
            [27.5, "From the plan beside from the send: the gap is the wait before each send."],
        ],
    },
    {
        "id": "limit",
        "number": "04",
        "title": "Which side was the limit",
        "duration": 17.0,
        "marks": {"cards": 1.0, "card": 1.4},
        "captions": [
            [0.0, "The verdict reads two shares. A share that reaches its limit names a side."],
            [5.5, "`late`: the tool's own sends that left late. `waited`: the requests that found no free stream."],
            [11.5, "Each verdict comes with both shares, so a reader can apply a stricter rule."],
        ],
    },
    {
        "id": "patterns",
        "number": "05",
        "title": "Four patterns of arrival",
        "duration": 18.5,
        "marks": {"sweep": 1.6, "sweep_end": 9.0},
        "captions": [
            [0.0, "Four patterns place the planned instants. Each one is a function of the command line."],
            [6.5, "Bursts plan many requests at one instant. A ramp changes the rate in a line."],
            [12.5, "Random gaps come from a seed. One seed and one count of workers plan the same instants."],
        ],
    },
    {
        "id": "request",
        "number": "06",
        "title": "Method, headers and body",
        "duration": 11.0,
        "marks": {"request": 4.3, "status": 6.6},
        "captions": [
            [0.0, "`--header`, `--content-type` and `--data`, or `-H`, `-T` and `-d`, set what each request carries."],
            [5.5, "The test route answers 200 only to this header, this type and this body."],
        ],
    },
    {
        "id": "protocols",
        "number": "07",
        "title": "h11, h2, h2 over TLS, and h3",
        "duration": 16.0,
        "marks": {"terminals": 1.2, "terminal": 1.1, "proof": 8.0},
        "captions": [
            [0.0, "`--http2` and `--http-version` choose the protocol. `--cacert` names the CA of the server's chain."],
            [7.5, "Each route answers 200 to its own version alone. So each status 200 shows the version."],
        ],
    },
    {
        "id": "placed",
        "number": "08",
        "title": "Where the workers run",
        "duration": 12.0,
        "marks": {"record": 3.4, "cores": 4.2},
        "captions": [
            [0.0, "`--cpus` holds each worker to one core of its list."],
            [5.5, "The JSON records how the run was made: the build, the arguments, the system, the CPU and the cores."],
        ],
    },
    {
        "id": "answer",
        "number": "09",
        "title": "When no answer comes",
        "duration": 22.0,
        "marks": {"notes": 4.6, "note": 2.5, "cases": 10.6, "case": 1.5, "exits": 17.0},
        "captions": [
            [0.0, "`-t` gives each request a time after its send. A request with no response by then fails."],
            [4.6, "The report names each cause, and counts the connections that the clients opened."],
            [10.6, "A wrong value names the flag's limits. A plan that cannot start names the cause."],
            [16.4, "The exit status says how the run ended: 3 means that no request got a response."],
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
