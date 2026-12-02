"""Runs a command on a pseudo-terminal, as a person's terminal runs it, and keeps each byte that
it wrote to stdout and stderr (decision 29).

    python3 tools/tty_run.py <output file> <command> [arguments...]

The command's environment is this one's, so `NO_COLOR=1 python3 tools/tty_run.py ...` runs it
with NO_COLOR. Exits with the command's status.
"""

import os
import pty
import sys

# The bytes one read takes from the terminal.
READ_BYTES = 65536


def main():
    output, command = sys.argv[1], sys.argv[2:]
    pid, terminal = pty.fork()
    if pid == 0:
        os.execvp(command[0], command)
    kept = bytearray()
    while True:
        try:
            chunk = os.read(terminal, READ_BYTES)
        except OSError:
            # Linux ends a terminal whose other side closed with EIO.
            break
        if not chunk:
            break
        kept += chunk
    _, status = os.waitpid(pid, 0)
    with open(output, "wb") as kept_file:
        kept_file.write(kept)
    sys.exit(os.waitstatus_to_exitcode(status))


if __name__ == "__main__":
    main()
