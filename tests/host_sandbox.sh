#!/bin/sh
# Tests the file access of WebAssembly modules run by bin/ink.js with
# --allow=fs and --dir: the same rules as the native sandbox (tests/sandbox.sh).
# Needs node. Exit status 0 = ok.
cd "$(dirname "$0")/.."
WIN=0
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) WIN=1 ;; esac
TMP="${TMPDIR:-/tmp}/ink-hostsb-$$"
mkdir -p "$TMP/root/sub" "$TMP/outside"
trap 'rm -rf "$TMP"' EXIT
node bin/ink.js build tests/sandbox/probe.ink -o "$TMP/probe.wasm" > /dev/null || { echo "host sandbox: build failed"; exit 1; }
printf 'SECRET' > "$TMP/outside/secret.txt"
printf 'inside' > "$TMP/root/in.txt"
printf 'nested' > "$TMP/root/sub/n.txt"
if [ "$WIN" -eq 1 ]; then
  W() { cygpath -w "$1"; }
  mk() { MSYS2_ARG_CONV_EXCL='*' cmd /c mklink "$1" "$(W "$2")" "$(W "$3")" > /dev/null || { echo "host sandbox: mklink $1 failed"; exit 1; }; }
  mk /J "$TMP/root/jout" "$TMP/outside"
  mk /H "$TMP/root/hard.txt" "$TMP/outside/secret.txt"
  ROOT=$(W "$TMP/root")
else
  ln -s "$TMP/outside" "$TMP/root/jout"
  ln "$TMP/outside/secret.txt" "$TMP/root/hard.txt"
  ROOT="$TMP/root"
fi
# WebAssembly GC needs Node 22+; older versions run the same program through the
# JavaScript back end (both use the same file access adapter)
if node -e 'process.exit(Number(process.versions.node.split(".")[0]) >= 22 ? 0 : 1)'; then RUN="exec $TMP/probe.wasm"; else RUN="run tests/sandbox/probe.ink --target=js"; fi
fail=0
check() { # expected args...
  want="$1"; shift
  got=$(node bin/ink.js $RUN --allow=io,fs,env --dir="$ROOT" -- "$@" 2>&1 | tr -d '\r')
  if [ "$got" != "$want" ]; then echo "host sandbox: probe $* -> '$got', expected '$want'"; fail=1; fi
}
check "read inside" read in.txt
check "read nested" read ./sub/n.txt
check "written" write new.txt hello
check "read hello" read new.txt
check "written" write in.txt replaced
check "read replaced" read in.txt
check "refused" read ../outside/secret.txt
check "refused" write ../outside/new.txt x
check "refused" read jout/secret.txt
check "refused" write jout/new.txt x
check "refused" read hard.txt
check "refused" write hard.txt overwritten
check "refused" read 'in.txt:stream'
check "refused" read sub
if [ "$WIN" -eq 1 ]; then check "refused" write CON x; check "refused" write nul.txt x; fi
[ "$(cat "$TMP/outside/secret.txt")" = "SECRET" ] || { echo "host sandbox: the file outside was changed"; fail=1; }
[ ! -e "$TMP/outside/new.txt" ] || { echo "host sandbox: a file was created outside"; fail=1; }
# a mistyped option must never grant capabilities
node bin/ink.js exec "$TMP/probe.wasm" --allow io -- read in.txt > /dev/null 2>&1; [ $? -eq 2 ] || { echo "host sandbox: '--allow io' must be a usage error"; fail=1; }
node bin/ink.js exec "$TMP/probe.wasm" --alow=io -- read in.txt > /dev/null 2>&1; [ $? -eq 2 ] || { echo "host sandbox: an unknown option must be a usage error"; fail=1; }
if [ "$WIN" -eq 1 ]; then MSYS2_ARG_CONV_EXCL='*' cmd /c rmdir "$(W "$TMP/root/jout")" > /dev/null 2>&1; fi
rm -f "$TMP/root/jout" "$TMP/root/hard.txt" 2> /dev/null
[ "$fail" -eq 0 ] && echo "host sandbox: ok"
exit $fail
