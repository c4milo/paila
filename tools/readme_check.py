"""Runs each command that README.md and docs/guide.md ask a reader to run, as the reader runs it.

    python3 tools/readme_check.py

Run it from the root of a clone. It reads each `sh` block of the README, then of the guide, as one
text, so the README's builds and quick start come first. A line that ends in a backslash joins the
next one, and a comment or a blank line is skipped. Each command must be a key of COMMANDS, which
says how the check runs it, or which other check runs it. A command of the two files that COMMANDS
lacks fails the check, and so does a key of COMMANDS that both files lost.

The check runs the README's builds, puts zig-out/bin on the PATH as the README asks, and starts
the test servers that the README starts. It then runs each command with these changes alone:

- Each test server binds a port that the system chooses, which stands for the README's 8090, 8080
  and 8443.
- `-d` takes 2 s at most and `--warmup` 1 s, except in the quick start, which runs as written.
- `request.bin`, `ca.pem` and `urls.txt` are files the check writes, and the gRPC call of an
  outside server goes to the test server's `/grpc`.

Last, it holds the guide's sample report and its JSON example to a run of the quick start, the
README's copy of that report to the guide's, and each exit status of its table to a run that ends
that way. The job `readme (x86-64 Linux)` of .github/workflows/ci.yml runs it on a runner with no
cache, after a checkout, as after a clone.
"""

import json
import os
import pathlib
import re
import shlex
import socket
import subprocess
import sys
import tempfile
import threading

ROOT = pathlib.Path(__file__).resolve().parent.parent
# The guide holds the README's reference: its examples, its sample report and its exit statuses.
DOCUMENTS = ("README.md", "docs/guide.md")
BIN = ROOT / "zig-out" / "bin"
# The longest plan and warm-up of a command the check shortens, in seconds.
SECONDS_MAX = 2
WARMUP_SECONDS_MAX = 1
# The quick start's claim: the stall of 50 ms holds its p99 latency, and not its p99 from the send.
STALL_P99_MIN_MS = 30.0
FROM_SEND_P99_MAX_MS = 10.0
# The seconds a server may take to print its port, and a command to end.
SERVER_START_SECONDS = 30
COMMAND_SECONDS = 600
UNITS_MS = {"ns": 1e-6, "µs": 1e-3, "ms": 1.0, "s": 1e3}

# How the check runs each command of the README: `build` runs it from the root, `serve` starts a
# server and reads its port, `env` sets a variable, `run` runs a paila command, and `step` names
# a step of `zig build` that the CI job `zig build test` runs, which must exist.
COMMANDS = {
    "git clone https://github.com/c4milo/paila": ("skip", "the CI job's checkout is the clone"),
    "cd paila": ("skip", "the check runs from the clone's root"),
    "zig build -Drelease": ("build",),
    "zig build stall-server -Drelease": ("build",),
    "zig-out/bin/stall_server --port 8090 50 1000 &": ("serve", "quick"),
    "paila -r 2000 -d 5s -c 2 http://127.0.0.1:8090/ok": ("run", "quick start"),
    "taskset -c 1 zig-out/bin/stall_server --port 8080 &": ("serve", "clear"),
    "taskset -c 1 zig-out/bin/stall_server --tls --port 8443 &": ("serve", "tls"),
    "export SSL_CERT_FILE=$PWD/tools/testdata/tls/identity.bundle.pem": ("env",),
    "paila -r 40k -d 30s -c 32 --cpus 2,3 http://127.0.0.1:8080/": ("run", "200"),
    "paila -r 40k -d 30s -c 32 -s 16 --http-version 2 http://127.0.0.1:8080/": ("run", "200"),
    "paila -r 40k -d 30s -c 32 --warmup 10s -t 500ms http://127.0.0.1:8080/": ("run", "200"),
    "paila --bursts 100/250ms -d 30s -c 16 http://127.0.0.1:8080/": ("run", "200"),
    "paila -r 1k --ramp-to 20k -d 60s -c 32 http://127.0.0.1:8080/": ("run", "200"),
    "paila -r 5k --arrivals random --seed 7 -d 30s -c 16 http://127.0.0.1:8080/": ("run", "200"),
    "paila -r 2k,5k,10k,20k,40k -d 10s -c 32 --bound p99=10ms http://127.0.0.1:8080/": ("run", "ladder"),
    "paila -r 10k -d 10s -c 8 http://localhost:8080/": ("run", "200"),
    "paila -r 10k -d 10s -c 8 -s 16 --http-version 2 http://localhost:8080/": ("run", "200"),
    "paila -r 10k -d 10s -c 8 -s 16 --http-version 2 https://localhost:8443/": ("run", "200"),
    "paila -r 10k -d 10s -c 8 -s 16 --http-version 3 https://localhost:8443/": ("run", "200"),
    "paila -r 2k -d 10s -c 8 -X PUT -H \"authorization: Bearer x\" --content-type application/json "
    "--body '{\"name\":\"paila\"}' http://127.0.0.1:8080/items": ("run", "200"),
    "paila -r 2k -d 30s -c 8 --grpc --body-file request.bin --cacert ca.pem "
    "https://host:8443/connectrpc.eliza.v1.ElizaService/Say": ("run", "grpc"),
    "paila -r 2k -d 10s -c 8 --grpc --body hello https://localhost:8443/grpc": ("run", "grpc"),
    "paila -r 10k -d 30s -c 16 --urls urls.txt": ("run", "200"),
    "paila -r 20k -d 30s -c 16 --format json http://127.0.0.1:8080/ | jq '.paila.limit, "
    ".latencyPercentiles[\"p99\"]'": ("run", "jq"),
    "zig build test": ("step",),
    "zig build test-worker": ("step",),
    "zig build h2-check": ("step",),
    "zig build lint": ("step",),
    "python3 tools/readme_check.py": ("skip", "this check"),
}


def fail(message):
    print(f"readme_check: {message}", file=sys.stderr)
    sys.exit(1)


def commands(readme):
    """Each command of the README's `sh` blocks, with its continuations joined."""
    found, block, joined = [], False, ""
    for line in readme.splitlines():
        if line.startswith("```"):
            block = line == "```sh"
            continue
        if not block:
            continue
        joined += line.strip()
        if joined.endswith("\\"):
            joined = joined[:-1]
            continue
        command = re.sub(r"\s+#\s.*$", "", joined).strip()
        joined = ""
        if command and not command.startswith("#"):
            found.append(re.sub(r"\s+", " ", command))
    return found


def substituted(command, ports, as_written):
    """The command with the test servers' ports and the shorter times."""
    command = command.replace("host:8443/connectrpc.eliza.v1.ElizaService/Say", "localhost:8443/grpc")
    command = command.replace(":8090", f":{ports.get('quick', 0)}")
    command = command.replace(":8080", f":{ports.get('clear', 0)}").replace(":8443", f":{ports.get('tls', 0)}")
    if as_written:
        return command
    command = re.sub(r"-d (\d+)s", lambda m: f"-d {min(int(m.group(1)), SECONDS_MAX)}s", command)
    return re.sub(r"--warmup (\d+)s", lambda m: f"--warmup {min(int(m.group(1)), WARMUP_SECONDS_MAX)}s", command)


def serve(command, servers, ports, name):
    """Starts a test server on a port the system chooses, and reads the port it prints."""
    arguments = shlex.split(command.rstrip("& "))
    arguments = [("0" if previous == "--port" else word) for previous, word in zip([""] + arguments, arguments)]
    process = subprocess.Popen(arguments, cwd=ROOT, stdout=subprocess.PIPE, text=True)
    servers.append(process)
    line = process.stdout.readline()
    match = re.match(r"listening on port (\d+)", line)
    if not match:
        fail(f"`{command}` printed {line!r} and no port")
    ports[name] = int(match.group(1))


def shell(command, work, environment):
    result = subprocess.run(["bash", "-o", "pipefail", "-c", command], cwd=work, env=environment, capture_output=True,
                            text=True, timeout=COMMAND_SECONDS)
    return result.returncode, result.stdout, result.stderr


def milliseconds(text):
    number, unit = text.split()
    return float(number) * UNITS_MS[unit]


def report_line(output, label):
    for line in output.splitlines():
        if line.strip().startswith(label + " "):
            return line.strip()[len(label):].strip()
    fail(f"the report holds no `{label}` line:\n{output}")


def all_answered(command, output):
    reached = report_line(output, "reached")
    match = re.search(r"([\d,]+) answered, 0 failed, 0 refused, 0 unanswered", reached)
    if not match:
        fail(f"`{command}`: {reached}")
    return int(match.group(1).replace(",", ""))


def hold(command, kind, output):
    """Holds a run's output to what the README says of it."""
    if kind == "jq":
        lines = output.split()
        if len(lines) != 2 or json.loads(lines[0]) not in ("none", "server", "tool") or float(lines[1]) <= 0:
            fail(f"`{command}` printed {output!r}")
        return
    answered = all_answered(command, output)
    if report_line(output, "status") != f"200: {answered:,}":
        fail(f"`{command}`: status {report_line(output, 'status')}")
    if kind == "ladder" and not re.fullmatch(r"(≥ )?[\d,]+ req/s held with p99 under 10\.0 ms.*|no step held .*",
                                             report_line(output, "highest")):
        fail(f"`{command}`: highest {report_line(output, 'highest')}")
    if kind == "grpc" and report_line(output, "grpc") != f"0 OK: {answered:,}":
        fail(f"`{command}`: grpc {report_line(output, 'grpc')}")
    if kind == "quick start":
        latency = milliseconds(re.search(r"p99 ([\d.]+ \S+)", report_line(output, "latency")).group(1))
        from_send = milliseconds(re.search(r"p99 ([\d.]+ \S+)", report_line(output, "from send")).group(1))
        if latency < STALL_P99_MIN_MS or from_send >= FROM_SEND_P99_MAX_MS:
            fail(f"the quick start's p99 is {latency} ms from the plan and {from_send} ms from the send")


def write_files(work, ports):
    """The README's `request.bin` (a protobuf message), `ca.pem` and `urls.txt`."""
    (work / "request.bin").write_bytes(b"\x0a\x05hello")
    (work / "ca.pem").write_bytes((ROOT / "tools/testdata/tls/identity.bundle.pem").read_bytes())
    origin = f"http://127.0.0.1:{ports['clear']}"
    (work / "urls.txt").write_text(f"{origin}/\n{origin}/ok\n")


def run_one(command, state):
    """Runs one command of the README, as COMMANDS says."""
    action, environment = COMMANDS[command], state["environment"]
    if action[0] == "build":
        status, _, error = shell(command, ROOT, environment)
        if status != 0:
            fail(f"`{command}` ended with {status}:\n{error}")
    elif action[0] == "serve":
        serve(command, state["servers"], state["ports"], action[1])
        if action[1] == "clear":
            write_files(state["work"], state["ports"])
    elif action[0] == "env":
        name, value = command.removeprefix("export ").split("=", 1)
        environment[name] = value.replace("$PWD", str(ROOT))
    elif action[0] == "step" and command.split()[-1] not in steps(environment):
        fail(f"`{command}` names no step of `zig build -l`")
    elif action[0] == "run":
        runnable = substituted(command, state["ports"], action[1] == "quick start")
        status, output, error = shell(runnable, state["work"], environment)
        if status != 0:
            fail(f"`{runnable}` ended with {status}:\n{output}{error}")
        hold(runnable, action[1], output)
        if action[1] == "quick start":
            state["quick output"] = output
    print(f"ok    {command}")


def run_all(found, work, environment):
    state = {"servers": [], "ports": {}, "work": work, "environment": environment, "quick output": ""}
    try:
        for command in found:
            run_one(command, state)
        claims(state["ports"], work, environment, state["quick output"])
    finally:
        for process in state["servers"]:
            process.terminate()


def steps(environment):
    status, output, error = shell("zig build -l", ROOT, environment)
    if status != 0:
        fail(f"`zig build -l` ended with {status}:\n{error}")
    return {line.split()[0] for line in output.splitlines() if line.strip()}


def labels(report):
    """The label of each line of a report, but the first line's. A run prints `tail` only when its
    own lateness reaches 100 µs at p99.9, so the check leaves that line out."""
    found = [re.split(r"\s{2,}", line.strip())[0] for line in report.strip().splitlines()[1:] if line.strip()]
    return [label for label in found if label != "tail"]


def json_paths(value, prefix=""):
    if not isinstance(value, dict):
        return {prefix}
    paths = set()
    for key, inner in value.items():
        paths |= {prefix + "." + key} | json_paths(inner, prefix + "." + key)
    return paths


def text_block(document, heading):
    """The first `text` block after `heading`."""
    return document.split(heading, 1)[1].split("```text", 1)[1].split("```", 1)[0]


def same_sample(readme, guide):
    """The README's quick start shows the guide's sample report, line for line."""
    if text_block(readme, "## Quick start") != text_block(guide, "## The report"):
        fail("the report of the README's quick start differs from the guide's sample report")


def claims(ports, work, environment, quick_output):
    """The sample report, the JSON example and the exit statuses."""
    readme = documents()
    same_sample(*((ROOT / name).read_text() for name in DOCUMENTS))
    shown = labels(text_block(readme, "## The report"))
    run = labels(quick_output)
    if shown != run:
        fail(f"the README's sample report has the lines {shown}, and the quick start {run}")
    example = json.loads(readme.split("### JSON", 1)[1].split("```json", 1)[1].split("```", 1)[0])
    status, output, _ = shell(f"paila -r 2000 -d 2s -c 2 --format json http://127.0.0.1:{ports['quick']}/ok",
                              work, environment)
    missing = json_paths(example) - json_paths(json.loads(output))
    if status != 0 or missing:
        fail(f"the README's JSON example names {sorted(missing)}, which the JSON lacks")
    exits(ports, work, environment)
    print("ok    the sample report, the JSON example and each exit status")


def closed_port():
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        return listener.getsockname()[1]


def answer_once(listener):
    """Answers the first request it reads, the preamble's, and no other: a connection that paila
    opens after a timeout gets no answer either."""
    answered = False
    while True:
        connection, _ = listener.accept()
        if not answered:
            connection.recv(65536)
            connection.sendall(b"HTTP/1.1 200 OK\r\ncontent-length: 3\r\n\r\nok\n")
            answered = True
        threading.Thread(target=lambda held=connection: [None for _ in iter(lambda: held.recv(65536), b"")],
                         daemon=True).start()


def exits(ports, work, environment):
    """Each status of the README's table of exit statuses."""
    listener = socket.socket()
    listener.bind(("127.0.0.1", 0))
    listener.listen()
    threading.Thread(target=answer_once, args=(listener,), daemon=True).start()
    cases = [
        (2, f"paila -r 2000 -d 5s -c 2 -s 101 http://127.0.0.1:{ports['clear']}/"),
        (1, f"paila -r 100 -d 1s -c 1 http://127.0.0.1:{closed_port()}/"),
        (3, f"paila -r 100 -d 1s -c 1 -t 100ms http://127.0.0.1:{listener.getsockname()[1]}/"),
    ]
    for expected, command in cases:
        status, output, error = shell(command, work, environment)
        if status != expected:
            fail(f"`{command}` ended with {status}, and the README says {expected}:\n{output}{error}")


def documents():
    """The README and the guide, as one text."""
    return "\n".join((ROOT / name).read_text() for name in DOCUMENTS)


def main():
    readme = documents()
    found = commands(readme)
    unknown = [command for command in found if command not in COMMANDS]
    lost = [command for command in COMMANDS if command not in found]
    if unknown or lost:
        fail(f"commands of the README and the guide with no entry: {unknown}; entries both lost: {lost}")
    # A reader's shell: zig-out/bin on the PATH, as the README asks, and the system's trust store
    # until the README sets SSL_CERT_FILE. The output goes to a pipe, so the report is plain text.
    environment = dict(os.environ, PATH=f"{BIN}{os.pathsep}{os.environ['PATH']}")
    environment.pop("SSL_CERT_FILE", None)
    environment.pop("NO_COLOR", None)
    with tempfile.TemporaryDirectory() as directory:
        run_all(found, pathlib.Path(directory), environment)


if __name__ == "__main__":
    main()
