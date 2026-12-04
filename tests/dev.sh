#!/bin/sh
# Tests the `dev` effect (hardware devices: serial ports and device files).
# Needs ./build/ink and a C compiler. On POSIX systems with python3 it also
# talks to a pseudo-terminal as a pretend serial device.
#
#   CC="zig cc" tests/dev.sh      exit status: 0 ok, 1 failed
cd "$(dirname "$0")/.."
CC="${CC:-cc}"
LIBS="-lm"
EXE=""
NULLDEV="/dev/null"
WINDOWS=0
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) LIBS=""; EXE=".exe"; NULLDEV="NUL"; WINDOWS=1 ;; esac
TMP="${TMPDIR:-/tmp}/ink-dev-$$"
mkdir -p "$TMP"
SERVER=""
trap '[ -n "$SERVER" ] && kill $SERVER 2>/dev/null; rm -rf "$TMP"' EXIT
fail=0

if [ "${NATIVE:-0}" = 1 ]; then
  # the same program from the native back end (devices in lib/native.ink)
  "${INK:-./build/ink}" build tests/dev/serial.ink --target=native -o "$TMP/serial$EXE" > /dev/null || { echo "dev: native build failed"; exit 1; }
else
./build/ink build tests/dev/serial.ink -o "$TMP/serial.c" > /dev/null || { echo "dev: ink build failed"; exit 1; }
$CC -O1 -ffp-contract=off -o "$TMP/serial$EXE" "$TMP/serial.c" $LIBS > "$TMP/cc.log" 2>&1 || { echo "dev: C compiler failed"; grep -i error "$TMP/cc.log" | head -5; exit 1; }
fi

# an empty INK_ALLOW_DEV allows nothing; without the variable there is no restriction
(unset INK_ALLOW_DEV; "$TMP/serial$EXE" "$NULLDEV") 2>&1 | tr -d '\r' > "$TMP/free.txt"
if ! grep -q "^wrote 13" "$TMP/free.txt"; then echo "dev: the null device must open without INK_ALLOW_DEV"; head -3 "$TMP/free.txt"; fail=1; fi
(INK_ALLOW_DEV=""; export INK_ALLOW_DEV; "$TMP/serial$EXE" "$NULLDEV") 2>&1 | tr -d '\r' > "$TMP/denied.txt"
if ! grep -q "^open: dev_open: '$NULLDEV': not allowed" "$TMP/denied.txt"; then echo "dev: a device opened with an empty INK_ALLOW_DEV"; head -3 "$TMP/denied.txt"; fail=1; fi

# the null device: writable, not a serial port, nothing to read; other names stay refused
INK_ALLOW_DEV="other,$NULLDEV" "$TMP/serial$EXE" "$NULLDEV" unlisted-device 2>&1 | tr -d '\r' > "$TMP/null.txt"
for want in "refused: dev_open: 'unlisted-device': not allowed" "serial: dev_serial: not a serial port" "wrote 13" "read: dev_read: end of input" "after close: dev_read: the device is closed"; do
  if ! grep -qF "$want" "$TMP/null.txt"; then echo "dev: null device: missing '$want'"; cat "$TMP/null.txt"; fail=1; fi
done
INK_ALLOW_DEV="*" "$TMP/serial$EXE" ink-no-such-device 2>&1 | tr -d '\r' > "$TMP/missing.txt"
if ! grep -q "cannot open the device" "$TMP/missing.txt"; then echo "dev: a missing device must be an error"; fail=1; fi

# a pretend serial device (pseudo-terminal): settings, write, read with a time limit
PY=""
if [ "$WINDOWS" -eq 0 ]; then
  for p in python3 python; do if command -v "$p" > /dev/null 2>&1; then PY="$p"; break; fi; done
fi
if [ -n "$PY" ]; then
  "$PY" tests/dev/pty_echo.py > "$TMP/port.txt" &
  SERVER=$!
  for i in 1 2 3 4 5 6 7 8 9 10; do [ -s "$TMP/port.txt" ] && break; sleep 0.5; done
  PORT=$(tr -d '\r\n' < "$TMP/port.txt")
  if [ -z "$PORT" ]; then
    echo "dev: the pretend serial device did not start"; fail=1
  else
    INK_ALLOW_DEV="$PORT" "$TMP/serial$EXE" "$PORT" 2>&1 > "$TMP/pty.txt"
    for want in "serial: ok" "odd speed: dev_serial: not a serial port, or a speed" "wrote 13" "answer: HELLO DEVICE" "quiet: 0 bytes" "after close: dev_read: the device is closed"; do
      if ! grep -qF "$want" "$TMP/pty.txt"; then echo "dev: serial: missing '$want'"; cat "$TMP/pty.txt"; fail=1; fi
    done
  fi
else
  echo "dev: serial test skipped (needs a POSIX system with python3)"
fi

if [ "${NATIVE:-0}" = 1 ]; then
  [ "$fail" -eq 0 ] && echo "dev (native): ok"
  exit $fail
fi
# programs without `dev` contain no device code; the other targets accept the code
./build/ink build tests/cases/arith.ink -o "$TMP/plain.c" > /dev/null
if grep -q '^#define INK_USE_DEV' "$TMP/plain.c"; then echo "dev: device code enabled in a program without dev"; fail=1; fi
for target in wasm js; do
  if ! ./build/ink build tests/dev/serial.ink --target=$target -o "$TMP/x.out" > "$TMP/t.log" 2>&1; then echo "dev: serial.ink must build for --target=$target"; head -3 "$TMP/t.log"; fail=1; fi
done
if [ -n "$WASMTIME" ]; then
  ./build/ink build tests/dev/serial.ink --target=wasm -o "$TMP/serial.wasm" > /dev/null
  if ! "$WASMTIME" run -W gc=y -W function-references=y "$TMP/serial.wasm" x 2>&1 | grep -q 'devices are not available here'; then echo "dev: WebAssembly must report that devices are not available"; fail=1; fi
fi

[ "$fail" -eq 0 ] && echo "dev: ok"
exit $fail
