"""The recorder of the walkthrough: it runs each command of the session for real, and keeps what
each one printed.

walkthrough.py calls `record(paila, stall_server)`, which returns the session as a dict. Each
server starts on port 0 and prints `listening on port <port>`, as tools/run_check.sh reads it.
A command runs with `paila` and `stall_server` on the PATH, from the root of the repository, so
the text on screen is the command that ran. A step that is shell, such as one that ends with
`; echo "exit $?"`, runs under `sh -c`. A text run runs on a pseudo-terminal through
tools/tty_run.py, as a person's terminal runs it, so paila writes its report in color (decision
29), and a run with `--progress live` draws its live line. Each server stops when the session ends.

The recorder checks what it keeps: INV-1 for each JSON result, the plan of each pattern against
the rows of its run, the status of each route that the video names, and each line a step expects.
"""

import datetime
import json
import os
import pathlib
import re
import shlex
import socket
import subprocess
import sys
import tempfile
import time

import plan

ROOT = pathlib.Path(__file__).resolve().parents[2]
IDENTITY = "tools/testdata/tls/identity.bundle.pem"
SERVER_WAIT_S = 10
# How often the recorder tries a stopped server's port until the port refuses a connection.
REFUSED_POLL_S = 0.05
RUN_WAIT_S = 120
# The seed of the random pattern. The recorder refuses a run whose reported seed differs, as a
# build that ignored --seed reported 1.
RANDOM_SEED = 7

# Each server of the session: its command line. `silent` answers the first request it reads and
# then none (tools/closing_server.py, decision 27).
SERVERS = {
    "plain": ["stall_server"],
    "stall": ["stall_server", "50", "1000"],
    "long": ["stall_server", "300", "1000"],
    "tls": ["stall_server", "--tls"],
    "pinned": ["taskset", "-c", "0", "stall_server"],
    "silent": ["python3", "tools/closing_server.py", "--silent"],
    "gone": ["stall_server"],
}
# The servers that stop as soon as they print their port, so the port has no server.
STOPPED = {"gone"}

# Each run of the session: its command, with {plain} and each other name of SERVERS for the port
# of that server and {cores} for the cores of --cpus, and whether its output is the text or JSON.
# A run with several commands takes the first whose JSON names the limit in `limit`. A run must
# end with an exit status of `statuses`, 0 alone when it names none. `expect` is a line that its
# output must hold, with the escape codes of its colors left out. A `shell` run runs under
# `sh -c`. A `progress` run keeps each frame of its live line apart from its report.
URL = "http://127.0.0.1:{plain}/ok"
RUNS = {
    "version": {"commands": ["paila --version"], "output": "text"},
    "help": {"commands": ["paila --help"], "output": "text"},
    "first": {"commands": [f"paila -r 10k -d 3s -c 4 -s 4 --http-version 2 --progress live {URL}"], "output": "text", "progress": True},
    "stall_text": {"commands": ["paila -r 2k -d 4s --warmup 1s -c 2 http://127.0.0.1:{stall}/ok"], "output": "text"},
    "stall_json": {
        "commands": ["paila -r 2k -d 4s --warmup 1s -c 2 --format json http://127.0.0.1:{stall}/ok"],
        "output": "json",
        "histograms": True,
    },
    "limit_none": {
        "commands": [f"paila -r 10k -d 2s -c 4 -s 4 --http-version 2 --format json {URL}"] * 3,
        "output": "json",
        "limit": "none",
    },
    "limit_server": {
        "commands": ["paila -r 2k -d 2s -c 2 --format json http://127.0.0.1:{long}/ok"] * 2,
        "output": "json",
        "limit": "server",
    },
    "limit_tool": {
        "commands": [
            f"paila -r {rate} -d 2s -c 32 -s 16 --http-version 2 --workers 1 --format json {URL}"
            for rate in ("100k", "200k", "400k")
        ],
        "output": "json",
        "limit": "tool",
    },
    "pattern_even": {"commands": [f"paila -r 40 -d 2s -c 4 --format json {URL}"], "output": "json"},
    "pattern_bursts": {
        "commands": [f"paila --bursts 10/250ms -d 2s -c 4 --format json {URL}"],
        "output": "json",
    },
    "pattern_ramp": {"commands": [f"paila -r 10 --ramp-to 70 -d 2s -c 4 --format json {URL}"], "output": "json"},
    "pattern_random": {
        "commands": [f"paila -r 40 --arrivals random --seed {RANDOM_SEED} -d 2s -c 4 --format json {URL}"],
        "output": "json",
    },
    "request": {
        "commands": [
            'paila -r 2k -d 1s -c 2 --header "X-Paila: a check" --content-type text/plain '
            '--body "the body of the check" http://127.0.0.1:{plain}/post'
        ],
        "output": "text",
        "status": "200",
    },
    "h11": {"commands": ["paila -r 2k -d 2s -c 4 http://127.0.0.1:{plain}/h11"], "output": "text", "status": "200"},
    "h2": {"commands": ["paila -r 2k -d 2s -c 4 -s 4 --http-version 2 http://127.0.0.1:{plain}/h2"], "output": "text", "status": "200"},
    "h2_tls": {
        "commands": [f"paila -r 2k -d 2s -c 4 -s 4 --http-version 2 --cacert {IDENTITY} https://localhost:{{tls}}/h2"],
        "output": "text",
        "status": "200",
    },
    "h3": {
        "commands": [f"paila -r 2k -d 2s -c 4 -s 4 --http-version 3 --cacert {IDENTITY} https://localhost:{{tls}}/h3"],
        "output": "text",
        "status": "200",
    },
    "grpc_ok": {
        "commands": ['paila -r 2k -d 2s -c 4 --grpc --body "a gRPC message" http://127.0.0.1:{plain}/grpc'],
        "output": "text",
        "status": "200",
        "expect": r"^\s+grpc\s+0 OK\b",
    },
    "grpc_unavailable": {
        "commands": ["paila -r 2k -d 2s -c 4 --grpc http://127.0.0.1:{plain}/grpc-unavailable"],
        "output": "text",
        "status": "200",
        "expect": r"^\s+grpc\s+14 UNAVAILABLE\b",
    },
    "placed": {
        "commands": [f"paila -r 1k -d 2s -c 4 --cpus {{cores}} --format json {URL}"],
        "output": "json",
        "excerpt": ["backend", "workers", "workerCpu", "environment"],
    },
    "timeout": {
        "commands": ["paila -r 1k -d 2s -t 100ms -c 2 http://127.0.0.1:{long}/ok"],
        "output": "text",
        "expect": r"^\s+errors\s+.*timeout",
    },
    "busy_default": {
        "commands": ["paila -r 400 -d 3s -c 2 --cpus {cores} http://127.0.0.1:{pinned}/ok"],
        "output": "text",
    },
    "busy_poll": {
        "commands": ["paila -r 400 -d 3s -c 2 --cpus {cores} --busy-poll http://127.0.0.1:{pinned}/ok"],
        "output": "text",
    },
    "refused_value": {
        "commands": [f'paila -r 2k -d 10s -c 2000 {URL}; echo "exit $?"'],
        "output": "text",
        "shell": True,
        "expect": r"^exit 2$",
    },
    "no_server": {
        "commands": ['paila -r 100 -d 1s -c 2 http://127.0.0.1:{gone}/ok; echo "exit $?"'],
        "output": "text",
        "shell": True,
        "expect": r"^exit 1$",
    },
    "no_response": {
        "commands": ['paila -r 50 -d 1s -t 100ms -c 1 http://127.0.0.1:{silent}/ok; echo "exit $?"'],
        "output": "text",
        "shell": True,
        "expect": r"^exit 3$",
    },
}


def wait_refused(port):
    """Waits until `port` refuses a connection. A server's io_uring ring outlives its process for
    a moment, and its listening socket then completes a handshake and closes it, so paila would
    name the cause `closed` and not `refused`."""
    deadline = time.monotonic() + SERVER_WAIT_S
    while time.monotonic() < deadline:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=SERVER_WAIT_S):
                pass
        except ConnectionRefusedError:
            return
        time.sleep(REFUSED_POLL_S)
    raise SystemExit(f"walkthrough: port {port} still takes connections after its server stopped")


class Session:
    """The servers of one recording, and the environment each command runs in."""

    def __init__(self, paila, stall_server):
        self.scratch = tempfile.TemporaryDirectory()
        bin_dir = pathlib.Path(self.scratch.name) / "bin"
        bin_dir.mkdir()
        # The commands name the programs as a reader types them: each is a link on the PATH.
        for name, target in (("paila", paila), ("stall_server", stall_server)):
            (bin_dir / name).symlink_to(pathlib.Path(target).resolve())
        self.env = dict(os.environ, PATH=str(bin_dir) + os.pathsep + os.environ.get("PATH", ""))
        self.servers = {}
        self.ports = {}

    def start(self, name):
        """Starts a server once, and returns what it printed up to `listening on port`."""
        if name in self.servers:
            return self.servers[name]["output"]
        log = pathlib.Path(self.scratch.name) / f"{name}.log"
        with log.open("w") as out:
            process = subprocess.Popen(SERVERS[name], cwd=ROOT, env=self.env, stdout=out, stderr=subprocess.STDOUT)
        deadline = time.monotonic() + SERVER_WAIT_S
        while time.monotonic() < deadline:
            lines = log.read_text().splitlines()
            ports = [int(m.group(1)) for m in map(re.compile(r"^listening on port (\d+)$").match, lines) if m]
            if ports:
                self.servers[name] = {"process": process, "output": lines}
                self.ports[name] = ports[0]
                if name in STOPPED:
                    process.terminate()
                    process.wait(timeout=SERVER_WAIT_S)
                    wait_refused(ports[0])
                return lines
            if process.poll() is not None:
                break
            time.sleep(0.1)
        process.kill()
        raise SystemExit(f"walkthrough: {' '.join(SERVERS[name])} printed no port:\n{log.read_text()}")

    def stop(self):
        for server in self.servers.values():
            server["process"].terminate()
        for server in self.servers.values():
            try:
                server["process"].wait(timeout=SERVER_WAIT_S)
            except subprocess.TimeoutExpired:
                server["process"].kill()
                server["process"].wait()
        self.scratch.cleanup()

    def run(self, command, shell=False, terminal=False):
        """Runs one command, and returns its exit status, its stderr and its stdout. On a terminal
        the two are one stream, as a person sees them, and the third value holds it."""
        argv = ["sh", "-c", command] if shell else shlex.split(command)
        if terminal:
            return self.run_on_terminal(argv)
        done = subprocess.run(
            argv,
            cwd=ROOT,
            env=self.env,
            capture_output=True,
            text=True,
            timeout=RUN_WAIT_S,
            check=False,
        )
        return done.returncode, done.stderr, done.stdout


def run_on_terminal(session, argv):
    """Runs `argv` on a pseudo-terminal with colors on, and returns its status and its bytes."""
    capture = pathlib.Path(session.scratch.name) / "terminal.bin"
    env = {name: value for name, value in session.env.items() if name != "NO_COLOR"}
    env["TERM"] = "xterm-256color"
    done = subprocess.run(
        ["python3", "tools/tty_run.py", str(capture), *argv],
        cwd=ROOT,
        env=env,
        capture_output=True,
        text=True,
        timeout=RUN_WAIT_S,
        check=False,
    )
    text = capture.read_bytes().decode("utf-8", errors="replace").replace("\r\n", "\n")
    return done.returncode, "", text


Session.run_on_terminal = run_on_terminal
ESCAPE = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
# What paila writes before each frame of its live line: the start of the line, and its erase.
ERASE_LINE = "\r\x1b[2K"


def plain(text):
    """The text as a reader sees it, with the escape codes of its colors left out."""
    return ESCAPE.sub("", text)


def cores():
    """The cores of --cpus: the last two that this process may run on, as run_check.sh picks."""
    allowed = sorted(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else [0]
    return ",".join(str(core) for core in allowed[-2:])


def servers_of(command):
    return [name for name in SERVERS if "{" + name + "}" in command]


def filled(session, command):
    for name in servers_of(command):
        session.start(name)
    return command.format(cores=cores(), **session.ports)


def lines_of(text):
    return [line.rstrip() for line in text.splitlines()]


def check_inv1(name, result):
    """INV-1: each planned request ended one of four ways."""
    requests = result["paila"]["requests"]
    ends = requests["answered"] + requests["failed"] + requests["refused"] + requests["unanswered"]
    if requests["planned"] != ends:
        raise SystemExit(f"walkthrough: {name}: INV-1 does not hold: {requests}")


def kept(result, histograms):
    """The JSON a run keeps: each member, and the histograms only where a chart reads them."""
    if not histograms:
        result["paila"].pop("histograms", None)
    return result


def excerpt(stdout, names):
    """The lines of the JSON as paila wrote them that hold the members `names` of `paila`, with
    each line of a member that spans several, in the order paila wrote them."""
    lines = lines_of(stdout)
    chosen = []
    index = 0
    last = -1
    while index < len(lines):
        line = lines[index]
        member = re.match(r'^(\s+)"([^"]+)":', line)
        index += 1
        if not member or member.group(2) not in names:
            continue
        # A `⋯` at the member's indent stands for each run of lines left out.
        if index - 1 != last + 1:
            chosen.append(member.group(1) + "⋯")
        chosen.append(line)
        if line.endswith("{") or line.endswith("["):
            while index < len(lines):
                chosen.append(lines[index])
                index += 1
                if re.match(member.group(1) + r"[}\]]", chosen[-1]):
                    break
        last = index - 1
    if last != len(lines) - 1:
        chosen.append(chosen[-1][: len(chosen[-1]) - len(chosen[-1].lstrip())] + "⋯")
    return chosen


def record_run(session, name, spec):
    """Runs a step's commands, and keeps the first that gives what the step asks for."""
    entry = None
    for template in spec["commands"]:
        command = filled(session, template)
        text_run = spec["output"] == "text"
        status, stderr, stdout = session.run(command, spec.get("shell", False), text_run)
        seen = plain(stderr + stdout)
        if status not in spec.get("statuses", (0,)):
            raise SystemExit(f"walkthrough: {command} ended with status {status}:\n{seen}")
        entry = {"command": command, "status": status, "stderr": lines_of(stderr)}
        if "expect" in spec and not re.search(spec["expect"], seen, re.M):
            raise SystemExit(f"walkthrough: {command} printed no line that matches {spec['expect']}:\n{seen}")
        if text_run:
            if spec.get("progress"):
                parts = stdout.split(ERASE_LINE)
                entry["frames"] = [part for part in parts[:-1] if part]
                stdout = parts[-1]
                if not entry["frames"]:
                    raise SystemExit(f"walkthrough: {command} drew no live line")
            entry["output"] = lines_of(stdout)
            if "status" in spec and not re.search(r"^\s+status\s+(?:\S+\s)*?" + spec["status"] + r"\b", plain(stdout), re.M):
                raise SystemExit(f"walkthrough: {command} has no status {spec['status']}:\n{plain(stdout)}")
            return entry
        result = json.loads(stdout)
        check_inv1(name, result)
        entry["result"] = kept(result, spec.get("histograms", False))
        if "excerpt" in spec:
            entry["excerpt"] = excerpt(stdout, spec["excerpt"])
        if "limit" not in spec or result["paila"]["limit"] == spec["limit"]:
            return entry
        print(f"walkthrough: {name}: the limit was {result['paila']['limit']}, not {spec['limit']}", file=sys.stderr)
    print(f"walkthrough: {name}: kept a run whose limit is {entry['result']['paila']['limit']}", file=sys.stderr)
    return entry


def check_seed(entry):
    reported = entry["result"]["paila"]["pattern"].get("seed")
    if reported != RANDOM_SEED:
        raise SystemExit(
            f"walkthrough: the run planned seed {reported}, and its command named --seed {RANDOM_SEED}: "
            "this paila ignores --seed"
        )


def plans_of(runs):
    """The planned instants of each pattern's run, recomputed from its flags, and held to the
    requests that its rows say it planned in each second."""
    plans = {}
    for name in ("even", "bursts", "ramp", "random"):
        entry = runs["pattern_" + name]
        paila = entry["result"]["paila"]
        if name == "random":
            check_seed(entry)
        instants = plan.instants(paila["pattern"], paila["rate"], paila["seconds"], paila["workers"])
        rows = plan.rows(instants, paila["seconds"])
        reported = [row["planned"] for row in paila["perSecond"]]
        if rows != reported:
            raise SystemExit(f"walkthrough: the plan of {name} gives rows {rows}, and the run planned {reported}")
        plans[name] = {"instants_ms": [round(ns / 1e6, 3) for ns in instants], "rows": rows}
    return plans


def record(paila, stall_server):
    """Records the whole session, and returns it."""
    session = Session(paila, stall_server)
    runs = {}
    try:
        for name, spec in RUNS.items():
            print(f"walkthrough: recording {name}", file=sys.stderr)
            runs[name] = record_run(session, name, spec)
        servers = {
            name: {
                "command": " ".join([*SERVERS[name], "&"]),
                "output": session.servers[name]["output"],
                "stopped": name in STOPPED,
            }
            for name in session.servers
        }
    finally:
        session.stop()
    return {
        "format": 1,
        "recorded": datetime.date.today().isoformat(),
        "servers": servers,
        "runs": runs,
        "plans": plans_of(runs),
    }
