#!/usr/bin/env python3
"""Records paila's walkthrough for real, and renders it as a video with HyperFrames.

    python3 tools/walkthrough/walkthrough.py <paila> <stall_server> [--out <dir>]
    python3 tools/walkthrough/walkthrough.py --render-only [--out <dir>]
    python3 tools/walkthrough/walkthrough.py <paila> <stall_server> --record-only
    python3 tools/walkthrough/walkthrough.py --render-only --snapshot 3,10.5 [--out <dir>]
    python3 tools/walkthrough/walkthrough.py --stills-only [--out <dir>]

The first form runs each command of the session with the two programs, writes what they printed
to tools/walkthrough/session.json, and draws that file into <dir>/stall.svg and renders it into
<dir>/walkthrough.mp4. The second draws and renders the session.json that is there. The third
records alone, the fourth writes a PNG of each second named, and the fifth draws the still alone.
<dir> is zig-out/walkthrough when absent, and docs/media for the README.

The recorder is record.py, the renderer render.py, the still stills.py, and the words and times of
each chapter are chapters.py. The composition is composition/: HTML, CSS and scripts, which draw
each frame from the time alone.
"""

import argparse
import json
import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
# The tool leaves no __pycache__ beside its scripts in the repository.
sys.dont_write_bytecode = True

import record  # noqa: E402
import render  # noqa: E402
import stills  # noqa: E402

SESSION = HERE / "session.json"
ROOT = HERE.parents[1]


def arguments():
    parser = argparse.ArgumentParser(description="Record and render paila's walkthrough.")
    parser.add_argument("paila", nargs="?", help="the paila program to record")
    parser.add_argument("stall_server", nargs="?", help="the test server of tools/stall_server.zig")
    parser.add_argument("--out", default=str(ROOT / "zig-out" / "walkthrough"), help="where the video goes")
    parser.add_argument("--record-only", action="store_true", help="record, and render nothing")
    parser.add_argument("--render-only", action="store_true", help="render the session.json that is there")
    parser.add_argument("--stills-only", action="store_true", help="draw the still of the session.json that is there, and render nothing")
    parser.add_argument("--snapshot", metavar="SECONDS", help="write a PNG of each second named, as 3,10.5, in place of the video")
    parsed = parser.parse_args()
    if parsed.record_only and parsed.render_only:
        parser.error("--record-only and --render-only exclude each other")
    if not parsed.render_only and not parsed.stills_only and not (parsed.paila and parsed.stall_server):
        parser.error("recording needs the paths of paila and stall_server")
    return parsed


def main():
    parsed = arguments()
    if parsed.stills_only:
        stills.write(json.loads(SESSION.read_text()), pathlib.Path(parsed.out))
        return
    if not parsed.render_only:
        session = record.record(parsed.paila, parsed.stall_server)
        SESSION.write_text(json.dumps(session, indent=1, ensure_ascii=False) + "\n")
        print(f"walkthrough: wrote {SESSION}", file=sys.stderr)
    if parsed.record_only:
        return
    session = json.loads(SESSION.read_text())
    if parsed.snapshot:
        render.snapshot(session, pathlib.Path(parsed.out), [float(second) for second in parsed.snapshot.split(",")])
        return
    stills.write(session, pathlib.Path(parsed.out))
    render.render(session, pathlib.Path(parsed.out))


if __name__ == "__main__":
    main()
