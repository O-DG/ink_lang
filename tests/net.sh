#!/bin/sh
# Tests the `net` effect (outgoing TCP connections of native programs).
# Needs ./build/ink, a C compiler and python3 (for the local echo server).
#
#   CC="zig cc" tests/net.sh      exit status: 0 ok, 1 failed, 77 skipped (no python)
cd "$(dirname "$0")/.."
PY=""
for p in python3 python; do if command -v "$p" > /dev/null 2>&1 && "$p" -c 'import sys; sys.exit(0 if sys.version_info[0] == 3 else 1)' 2> /dev/null; then PY="$p"; break; fi; done
[ -n "$PY" ] || { echo "net: skipped (python3 not found)"; exit 77; }
CC="${CC:-cc}"
LIBS="-lm"
EXE=""
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) LIBS="-lws2_32"; EXE=".exe" ;; esac
TMP="${TMPDIR:-/tmp}/ink-net-$$"
mkdir -p "$TMP"
fail=0
# bld NAME OUT: tests/net/NAME.ink as the program OUT, with the C back end, or with the
# native back end when NATIVE=1 (its sockets are written in Ink: lib/native.ink)
NATIVE="${NATIVE:-0}"
bld() {
  if [ "$NATIVE" = 1 ]; then
    "${INK:-./build/ink}" build "tests/net/$1.ink" --target=native -o "$2$EXE" > /dev/null
    return $?
  fi
  ./build/ink build "tests/net/$1.ink" -o "$2.c" > /dev/null && $CC -O1 -ffp-contract=off -o "$2" "$2.c" $LIBS > "$2.log" 2>&1
}

bld client "$TMP/client" || { echo "net: building the client failed"; exit 1; }

"$PY" tests/net/echo_server.py > "$TMP/port.txt" &
SERVER=$!
trap 'kill $SERVER 2>/dev/null; rm -rf "$TMP"' EXIT
for i in 1 2 3 4 5 6 7 8 9 10; do [ -s "$TMP/port.txt" ] && break; sleep 0.5; done
PORT=$(tr -d '\r\n' < "$TMP/port.txt")
[ -n "$PORT" ] || { echo "net: the echo server did not start"; exit 1; }

cat > "$TMP/want.txt" <<EOF
sent 10
echo: hello ink
big: 100000 true
net_recv: timed out
net_send: the connection is closed
done
net_connect: connection not allowed (the host:port is not listed in INK_ALLOW_NET)
net_connect: connection failed
net_connect: invalid argument
EOF
INK_ALLOW_NET="127.0.0.1:$PORT,127.0.0.1:1" "$TMP/client" "$PORT" 2> "$TMP/err.txt" | tr -d '\r' > "$TMP/got.txt"
if ! cmp -s "$TMP/want.txt" "$TMP/got.txt"; then echo "net: wrong output"; diff "$TMP/want.txt" "$TMP/got.txt" | head -12; cat "$TMP/err.txt"; fail=1; fi

# an empty INK_ALLOW_NET allows nothing, not even the test server
INK_ALLOW_NET="" "$TMP/client" "$PORT" 2> /dev/null | tr -d '\r' | head -1 > "$TMP/got2.txt"
if [ "$(cat "$TMP/got2.txt")" != "error: net_connect: connection not allowed (the host:port is not listed in INK_ALLOW_NET)" ]; then echo "net: connection without permission: $(cat "$TMP/got2.txt")"; fail=1; fi
# a different port than the allowed one is refused as well
INK_ALLOW_NET="127.0.0.1:1,localhost:$PORT" "$TMP/client" "$PORT" 2> /dev/null | tr -d '\r' | head -1 > "$TMP/got3.txt"
if [ "$(cat "$TMP/got3.txt")" != "error: net_connect: connection not allowed (the host:port is not listed in INK_ALLOW_NET)" ]; then echo "net: allow list is matched by exact host and port: $(cat "$TMP/got3.txt")"; fail=1; fi

# the classification of local addresses and the handle ids, against the real C runtime
if [ "$NATIVE" != 1 ]; then
{ printf 'static const char* const ink_files[] = { "x" };\nenum { INK_NFILES = 1 };\n#define INK_USE_NET 1\n'; cat runtime/ink_runtime.c; } > "$TMP/classify_runtime.c"
cp tests/net/classify.c "$TMP/classify.c"
if $CC -O1 -o "$TMP/classify" "$TMP/classify.c" $LIBS > "$TMP/cls.log" 2>&1; then
  "$TMP/classify" | tr -d '\r' > "$TMP/cls.txt"
  if [ "$(tail -1 "$TMP/cls.txt")" != "classify: ok" ]; then echo "net: address classification"; head -8 "$TMP/cls.txt"; fail=1; fi
else
  echo "net: building the classification test failed"; grep -i error "$TMP/cls.log" | head -3; fail=1
fi

# connection and listener ids, against the real runtime
cp tests/net/handles.c "$TMP/handles.c"
if $CC -O1 -o "$TMP/handles" "$TMP/handles.c" $LIBS > "$TMP/hnd.log" 2>&1; then
  "$TMP/handles" | tr -d '\r' > "$TMP/hnd.txt"
  if [ "$(tail -1 "$TMP/hnd.txt")" != "handles: ok" ]; then echo "net: handle ids"; head -8 "$TMP/hnd.txt"; fail=1; fi
else
  echo "net: building the handle test failed"; grep -i error "$TMP/hnd.log" | head -3; fail=1
fi
fi

# review regressions: stale handles, and a whole net_send bounded by its time limit
"$PY" tests/net/drip_server.py > "$TMP/drip.txt" &
DRIP=$!
trap 'kill $SERVER $DRIP 2>/dev/null; rm -rf "$TMP"' EXIT
for i in 1 2 3 4 5 6 7 8 9 10; do [ -s "$TMP/drip.txt" ] && break; sleep 0.5; done
DPORT=$(tr -d '\r\n' < "$TMP/drip.txt")
bld review8 "$TMP/r8" || { echo "net: building review8 failed"; fail=1; }
cat > "$TMP/want8.txt" <<EOF
net_send: the connection is closed
new connection still works: 4
echo: ping
true
EOF
INK_ALLOW_NET="127.0.0.1:$PORT,127.0.0.1:$DPORT" timeout 30 "$TMP/r8" "$PORT" "$DPORT" 2>&1 | tr -d '\r' > "$TMP/got8.txt"
if ! cmp -s "$TMP/want8.txt" "$TMP/got8.txt"; then echo "net: review8 regressions"; diff "$TMP/want8.txt" "$TMP/got8.txt" | head -8; fail=1; fi

# listening sockets: an Ink server and a Python client
bld server "$TMP/server" || { echo "net: building the server test failed"; fail=1; }
"$PY" tests/net/server_client.py "$TMP/server" | tr -d '\r' | sed '1s/^port [0-9]*$/port N/' > "$TMP/gotsrv.txt"
cat > "$TMP/wantsrv.txt" <<EOF
port N
client got: HELLO SERVER
served hello server
net_accept: timed out
true
net_accept: the connection is closed
net_listen: not allowed (the address:port is not listed in INK_ALLOW_LISTEN)
net_listen: cannot listen on that address (in use or not available)
net_listen: invalid argument (the address must be an IP address)
exit 0
EOF
if ! cmp -s "$TMP/wantsrv.txt" "$TMP/gotsrv.txt"; then echo "net: server test"; diff "$TMP/wantsrv.txt" "$TMP/gotsrv.txt" | head -12; fail=1; fi

# several clients at once with net_wait
bld multi "$TMP/multi" || { echo "net: building the multi-client test failed"; fail=1; }
"$PY" tests/net/multi_client.py "$TMP/multi" | tr -d '\r' | sed '1s/^port [0-9]*$/port N/' > "$TMP/gotmt.txt"
cat > "$TMP/wantmt.txt" <<EOF
port N
b got B1
a got A1
b got B2
got b1
got a1
got b2
clients 2, messages 3, closed 1
ready after quiet wait: 0
net_wait: the connection is closed
waited on nothing: 0 ready
done
exit 0
EOF
if ! cmp -s "$TMP/wantmt.txt" "$TMP/gotmt.txt"; then echo "net: multi-client test"; diff "$TMP/wantmt.txt" "$TMP/gotmt.txt" | head -12; fail=1; fi

# net_send_some (never waits), net_wait with nothing to watch, 25 connections waiting to be accepted
bld some "$TMP/some" || { echo "net: building the send_some test failed"; fail=1; }
"$TMP/some" 2>&1 | tr -d '\r' > "$TMP/gotsome.txt"
cat > "$TMP/wantsome.txt" <<EOF
connected 25, accepted 25
open 170, ready 0
peer true true
empty wait: 0 ready, waited true
send_some: blocked true, took some true, quick true
after reading: true 4
empty data: 0
closed: net_send_some: the connection is closed
EOF
if ! cmp -s "$TMP/wantsome.txt" "$TMP/gotsome.txt"; then echo "net: send_some test"; diff "$TMP/wantsome.txt" "$TMP/gotsome.txt" | head -12; fail=1; fi

if [ "$NATIVE" = 1 ]; then
  [ "$fail" -eq 0 ] && echo "net (native): ok"
  exit $fail
fi
# programs without `net` contain no socket code; other targets reject `net`
./build/ink build tests/cases/arith.ink -o "$TMP/plain.c" > /dev/null
if grep -q '^#define INK_USE_NET' "$TMP/plain.c"; then echo "net: socket code enabled in a program without net"; fail=1; fi
for prog in tests/net/client.ink tests/net/e0402.ink; do
  for target in wasm js; do
    if ./build/ink build "$prog" --target=$target -o "$TMP/x.out" > "$TMP/t.log" 2>&1 || ! grep -q 'E0402' "$TMP/t.log"; then echo "net: $prog --target=$target must be rejected with E0402"; head -3 "$TMP/t.log"; fail=1; fi
  done
done

[ "$fail" -eq 0 ] && echo "net: ok"
exit $fail
