#!/usr/bin/env python3
"""run_timed.py: runs a command, and writes its wall time and its CPU time as JSON.

The CPU time is the user and the system time of the command and of each child that it waited for,
as wait4 reports them. So `timeout` and `taskset` in front of a tool count the tool's time too.
The command keeps this program's standard input, output and error, and its exit status is this
program's.

    run_timed.py <out.json> <command> [<argument>...]

It needs python3 alone, on Linux or macOS.
"""

import json
import os
import sys
import time

SIGNAL_STATUS_BASE = 128
USAGE_STATUS = 2


def main():
    if len(sys.argv) < 3:
        print("usage: run_timed.py <out.json> <command> [<argument>...]", file=sys.stderr)
        return USAGE_STATUS
    out_path, command = sys.argv[1], sys.argv[2:]
    start = time.monotonic()
    pid = os.fork()
    if pid == 0:
        try:
            os.execvp(command[0], command)
        finally:
            os._exit(SIGNAL_STATUS_BASE - 1)
    _, status, usage = os.wait4(pid, 0)
    wall = time.monotonic() - start
    code = os.waitstatus_to_exitcode(status)
    record = {"user": usage.ru_utime, "system": usage.ru_stime, "wall": wall, "status": code, "command": command}
    with open(out_path, "w") as file:
        json.dump(record, file)
        file.write("\n")
    return code if code >= 0 else SIGNAL_STATUS_BASE - code


if __name__ == "__main__":
    sys.exit(main())
