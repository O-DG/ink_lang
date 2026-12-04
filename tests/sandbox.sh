#!/bin/sh
# Tests the file sandbox of native programs: reading and writing below the
# current directory works; "..", links and junctions leading outside, hard
# links and (on Windows) device names are refused, and nothing outside changes.
#
#   CC="zig cc" tests/sandbox.sh       exit status 0 = ok
cd "$(dirname "$0")/.."
CC="${CC:-cc}"
LIBS="-lm"
WIN=0
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) LIBS=""; WIN=1 ;; esac
TMP="${TMPDIR:-/tmp}/ink-sandbox-$$"
mkdir -p "$TMP/root/sub" "$TMP/outside"
trap 'rm -rf "$TMP"' EXIT
if [ "${NATIVE:-0}" = 1 ]; then
  # the same probe from the native back end (its sandbox is written in Ink: lib/native.ink)
  EXE=""
  if [ "$WIN" -eq 1 ]; then EXE=".exe"; fi
  "${INK:-./build/ink}" build tests/sandbox/probe.ink --target=native -o "$TMP/probe$EXE" > /dev/null || { echo "sandbox: native build failed"; exit 1; }
else
  ./build/ink build tests/sandbox/probe.ink -o "$TMP/probe.c" > /dev/null || { echo "sandbox: ink build failed"; exit 1; }
  $CC -O1 -ffp-contract=off -o "$TMP/probe" "$TMP/probe.c" $LIBS > "$TMP/cc.log" 2>&1 || { echo "sandbox: C compiler failed"; head -3 "$TMP/cc.log"; exit 1; }
fi
printf 'SECRET' > "$TMP/outside/secret.txt"
printf 'inside' > "$TMP/root/in.txt"
printf 'nested' > "$TMP/root/sub/n.txt"

# links: a directory link and a hard link inside the root, both leading outside
if [ "$WIN" -eq 1 ]; then
  W() { cygpath -w "$1"; }
  mk() { MSYS2_ARG_CONV_EXCL='*' cmd /c mklink "$1" "$(W "$2")" "$(W "$3")" > /dev/null || { echo "sandbox: mklink $1 failed"; exit 1; }; }
  mk /J "$TMP/root/jout" "$TMP/outside"
  mk /J "$TMP/root/jin" "$TMP/root/sub"
  mk /H "$TMP/root/hard.txt" "$TMP/outside/secret.txt"
else
  ln -s "$TMP/outside" "$TMP/root/jout"
  ln -s "$TMP/root/sub" "$TMP/root/jin"
  ln -s "$TMP/outside/secret.txt" "$TMP/root/flink.txt"
  ln "$TMP/outside/secret.txt" "$TMP/root/hard.txt"
fi

fail=0
check() { # expected-output args...
  want="$1"; shift
  got=$(cd "$TMP/root" && "$TMP/probe" "$@" 2>&1 | tr -d '\r')
  if [ "$got" != "$want" ]; then echo "sandbox: probe $* -> '$got', expected '$want'"; fail=1; fi
}
check "read inside" read in.txt
check "read nested" read sub/n.txt
check "read nested" read ./sub/./n.txt
check "written" write new.txt hello
check "read hello" read new.txt
check "written" write in.txt replaced
check "read replaced" read in.txt
check "refused" read ../outside/secret.txt
check "refused" read sub/../../outside/secret.txt
check "refused" write ../outside/new.txt x
check "refused" read jout/secret.txt
check "refused" write jout/new.txt x
# a link that stays inside: Windows checks where the opened file really is (allowed),
# POSIX never follows a link (refused)
if [ "$WIN" -eq 1 ]; then check "read nested" read jin/n.txt; else check "refused" read jin/n.txt; fi
check "refused" read hard.txt
check "refused" write hard.txt overwritten
check "refused" read sub
check "refused" read missing.txt
if [ "$WIN" -eq 1 ]; then
  check "refused" read CON
  check "refused" write nul.txt x
  check "refused" read 'in.txt:stream'
else
  check "refused" read flink.txt
  check "refused" write flink.txt x
fi
[ "$(cat "$TMP/outside/secret.txt")" = "SECRET" ] || { echo "sandbox: the file outside was changed"; fail=1; }
[ ! -e "$TMP/outside/new.txt" ] || { echo "sandbox: a file was created outside"; fail=1; }

# remove the links before the temporary directory is deleted (never their targets)
if [ "$WIN" -eq 1 ]; then
  MSYS2_ARG_CONV_EXCL='*' cmd /c rmdir "$(W "$TMP/root/jout")" > /dev/null 2>&1
  MSYS2_ARG_CONV_EXCL='*' cmd /c rmdir "$(W "$TMP/root/jin")" > /dev/null 2>&1
fi
rm -f "$TMP/root/jout" "$TMP/root/jin" "$TMP/root/flink.txt" "$TMP/root/hard.txt" 2> /dev/null
[ "$fail" -eq 0 ] && echo "sandbox: ok"
exit $fail
