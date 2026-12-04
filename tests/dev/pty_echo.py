"""A pretend serial device for tests/dev.sh (POSIX only): opens a pseudo-terminal,
prints the name of its device side, then answers every line in upper case."""
import os
import pty
import sys

master, slave = pty.openpty()
print(os.ttyname(slave), flush=True)
buf = b''
while True:
    try:
        data = os.read(master, 1024)
    except OSError:
        break
    if not data:
        break
    buf += data
    while b'\n' in buf:
        line, buf = buf.split(b'\n', 1)
        os.write(master, line.upper() + b'\n')
        if line.strip() == b'quit':
            sys.exit(0)
