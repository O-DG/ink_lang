#!/bin/sh
# Test runner for the self-hosted toolchain. Needs ./build/ink (see build.sh)
# and a C compiler; no other tools beyond a POSIX shell.
#
#   tests/run.sh [name-filter]
#   CC="zig cc" tests/run.sh
#
#   tests/cases/*.ink   compiled and run; stdout must equal the `//> ` lines,
#                       `//< ` lines are fed to stdin, and a `//trap: ` line
#                       must appear in the error output (exit status 3)
#   tests/errors/*.ink  must fail to compile with exactly the `//! CODE@LINE` list
#
# Skipped: programs whose expected output depends on a fixed clock, random
# source or virtual file system of the JavaScript test harness.
cd "$(dirname "$0")/.."
CC="${CC:-cc}"
CFLAGS="${CFLAGS:--O1} -ffp-contract=off"
LIBS="-lm -pthread"
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) LIBS="" ;; esac
INK="$(pwd)/build/ink"
FILTER="$1"
TMP="${TMPDIR:-/tmp}/ink-tests-$$"
mkdir -p "$TMP"
pass=0; fail=0; skipped=0

for path in tests/cases/*.ink; do
  file=$(basename "$path"); name=${file%.ink}
  case "$file" in *"$FILTER"*) ;; *) continue ;; esac
  case "$file" in time.ink|modules.ink) skipped=$((skipped + 1)); continue ;; esac
  grep '^//>' "$path" | cut -c5- | tr -d '\r' > "$TMP/_expected.txt"
  grep '^//< ' "$path" | cut -c5- | tr -d '\r' > "$TMP/_stdin.txt"
  trap_text=$(grep '^//trap: ' "$path" | head -1 | cut -c9- | tr -d '\r')
  if ! (cd tests/cases && "$INK" build "$file" -o "$TMP/$name.c") > "$TMP/_build.log" 2>&1; then
    fail=$((fail + 1)); echo "FAIL $file: ink build failed"; head -5 "$TMP/_build.log"; continue
  fi
  if ! $CC $CFLAGS -o "$TMP/$name" "$TMP/$name.c" $LIBS > "$TMP/_cc.log" 2>&1; then
    fail=$((fail + 1)); echo "FAIL $file: C compiler failed"; grep error "$TMP/_cc.log" | head -5; continue
  fi
  "$TMP/$name" < "$TMP/_stdin.txt" > "$TMP/_out.txt" 2> "$TMP/_err.txt"; status=$?
  tr -d '\r' < "$TMP/_out.txt" > "$TMP/_actual.txt"
  # a final line without a newline still counts as a line
  if [ -s "$TMP/_actual.txt" ] && [ "$(tail -c 1 "$TMP/_actual.txt" | wc -l)" -eq 0 ]; then echo >> "$TMP/_actual.txt"; fi
  if ! cmp -s "$TMP/_expected.txt" "$TMP/_actual.txt"; then
    fail=$((fail + 1)); echo "FAIL $file: output differs"; diff "$TMP/_expected.txt" "$TMP/_actual.txt" | head -6; continue
  fi
  if [ -n "$trap_text" ]; then
    if [ "$status" -ne 3 ] || ! grep -qF "runtime error: $trap_text" "$TMP/_err.txt"; then
      fail=$((fail + 1)); echo "FAIL $file: expected trap '$trap_text', got status $status: $(head -1 "$TMP/_err.txt")"; continue
    fi
  elif [ "$status" -ne 0 ]; then
    fail=$((fail + 1)); echo "FAIL $file: exit status $status: $(head -1 "$TMP/_err.txt")"; continue
  fi
  pass=$((pass + 1))
done

# WebAssembly back end: set WASMTIME to a wasmtime executable to compile every
# case with --target=wasm and run it there (a trap must stop the program).
if [ -n "$WASMTIME" ]; then
  for path in tests/cases/*.ink; do
    file=$(basename "$path"); name=${file%.ink}
    case "$file" in *"$FILTER"*) ;; *) continue ;; esac
    case "$file" in time.ink|modules.ink|rand.ink|files.ink|args.ink|threads.ink) skipped=$((skipped + 1)); continue ;; esac
    grep '^//>' "$path" | cut -c5- | tr -d '\r' > "$TMP/_expected.txt"
    grep '^//< ' "$path" | cut -c5- | tr -d '\r' > "$TMP/_stdin.txt"
    trap_text=$(grep '^//trap: ' "$path" | head -1 | cut -c9- | tr -d '\r')
    if ! (cd tests/cases && "$INK" build "$file" --target=wasm -o "$TMP/$name.wasm") > "$TMP/_build.log" 2>&1; then
      fail=$((fail + 1)); echo "FAIL $file (wasm): ink build failed"; head -5 "$TMP/_build.log"; continue
    fi
    "$WASMTIME" run -W gc=y -W function-references=y "$TMP/$name.wasm" < "$TMP/_stdin.txt" > "$TMP/_out.txt" 2> "$TMP/_err.txt"; status=$?
    tr -d '\r' < "$TMP/_out.txt" > "$TMP/_actual.txt"
    if [ -s "$TMP/_actual.txt" ] && [ "$(tail -c 1 "$TMP/_actual.txt" | wc -l)" -eq 0 ]; then echo >> "$TMP/_actual.txt"; fi
    if ! cmp -s "$TMP/_expected.txt" "$TMP/_actual.txt"; then
      fail=$((fail + 1)); echo "FAIL $file (wasm): output differs"; diff "$TMP/_expected.txt" "$TMP/_actual.txt" | head -6; continue
    fi
    if [ -n "$trap_text" ] && [ "$status" -eq 0 ]; then
      fail=$((fail + 1)); echo "FAIL $file (wasm): expected a trap"; continue
    fi
    if [ -z "$trap_text" ] && [ "$status" -ne 0 ]; then
      fail=$((fail + 1)); echo "FAIL $file (wasm): exit status $status: $(head -3 "$TMP/_err.txt" | tail -1)"; continue
    fi
    pass=$((pass + 1))
  done
fi

for path in tests/errors/*.ink; do
  file=$(basename "$path")
  case "$file" in *"$FILTER"*) ;; *) continue ;; esac
  grep '^//! ' "$path" | cut -c5- | tr -d '\r ' > "$TMP/_expected.txt"
  # every diagnostic (--brief shows a repeated one once): CODE@LINE from --json
  "$INK" check "$path" --json 2>/dev/null | tr -d '\r' | grep '"code": ' | sed -E 's/.*"code": "([A-Z0-9]+)".*"line": ([0-9]+), "col".*/\1@\2/' > "$TMP/_actual.txt"
  if cmp -s "$TMP/_expected.txt" "$TMP/_actual.txt"; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1)); echo "FAIL $file: diagnostics differ"; diff "$TMP/_expected.txt" "$TMP/_actual.txt" | head -8
  fi
done

# Formatter: tests/fmt/NAME.in.ink must format to NAME.out.ink, formatting must
# be stable, and the toolchain's own sources must already be formatted.
for path in tests/fmt/*.in.ink; do
  name=$(basename "$path" .in.ink)
  case "$name" in *"$FILTER"*) ;; *) continue ;; esac
  cp "$path" "$TMP/_fmt.ink"
  "$INK" fmt "$TMP/_fmt.ink" > /dev/null 2>&1
  if cmp -s "$TMP/_fmt.ink" "tests/fmt/$name.out.ink" && "$INK" fmt --check "$TMP/_fmt.ink" > /dev/null 2>&1; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1)); echo "FAIL fmt $name"; diff "tests/fmt/$name.out.ink" "$TMP/_fmt.ink" | head -6
  fi
done
if [ -z "$FILTER" ]; then
  if "$INK" fmt --check compiler/*.ink lib/prelude.ink tools/*.ink > "$TMP/_fmt.log" 2>&1; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1)); echo "FAIL fmt: sources are not formatted"; head -5 "$TMP/_fmt.log"
  fi
fi

# run.sh: compile and run in one step; the program's exit status is passed on.
if [ -z "$FILTER" ]; then
  out=$(CC="$CC" ./run.sh tests/cases/exit.ink 2>/dev/null); status=$?
  want=$(grep '^//>' tests/cases/exit.ink | cut -c5- | tr -d '\r')
  if [ "$(printf '%s' "$out" | tr -d '\r')" = "$want" ] && [ "$status" -eq 0 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL run.sh: status $status, output: $out"; fi
  CC="$CC" ./run.sh tests/cases/trap_index.ink > /dev/null 2>&1; status=$?
  if [ "$status" -eq 3 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL run.sh: a trap must give exit status 3, got $status"; fi
fi

# the net effect: a native client against a local echo server (skipped without python3)
if [ -z "$FILTER" ]; then
  CC="$CC" sh tests/net.sh > "$TMP/_net.log" 2>&1; status=$?
  if [ "$status" -eq 0 ]; then pass=$((pass + 1)); elif [ "$status" -eq 77 ]; then skipped=$((skipped + 1)); else fail=$((fail + 1)); echo "FAIL net"; head -12 "$TMP/_net.log"; fi
fi

# the file sandbox: links, hard links, "..", devices
if [ -z "$FILTER" ]; then
  if CC="$CC" sh tests/sandbox.sh > "$TMP/_sandbox.log" 2>&1; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL sandbox"; head -12 "$TMP/_sandbox.log"; fi
fi

# the same rules for WebAssembly modules run by bin/ink.js (needs node; skipped without it)
if [ -z "$FILTER" ]; then
  if command -v node > /dev/null 2>&1; then
    if sh tests/host_sandbox.sh > "$TMP/_hostsb.log" 2>&1; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL host sandbox"; head -12 "$TMP/_hostsb.log"; fi
  else
    skipped=$((skipped + 1))
  fi
fi

# ink lsp: a scripted editor session
if [ -z "$FILTER" ]; then
  if sh tests/lsp.sh "$INK" > "$TMP/_lsp.log" 2>&1; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL ink lsp"; head -12 "$TMP/_lsp.log"; fi
fi

# ink spec: the reference built into the compiler must be the current docs/SPEC.md
# (refresh it with tools/embed.ink after editing the specification).
if [ -z "$FILTER" ]; then
  "$INK" spec | tr -d '\r' > "$TMP/_spec.txt"
  tr -d '\r' < docs/SPEC.md > "$TMP/_spec_want.txt"
  if cmp -s "$TMP/_spec.txt" "$TMP/_spec_want.txt"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL ink spec: compiler/spec_text.ink is older than docs/SPEC.md (run tools/embed.ink and rebuild)"; fi
fi

# ink guide: the core leaves the topics out; every topic it names prints; an unknown one is an error.
if [ -z "$FILTER" ]; then
  ok=1
  "$INK" guide > "$TMP/_guide.txt" || ok=0
  if grep -q '^## Topic:' "$TMP/_guide.txt"; then ok=0; fi
  for t in files proc net dev ffi threads json dates feedback; do
    "$INK" guide "$t" | head -1 | grep -q "^## Topic: $t " || { ok=0; echo "guide topic $t"; }
    grep -q "ink guide $t" docs/GUIDE.md || { ok=0; echo "guide topic $t is not named in the core"; }
  done
  "$INK" guide nonsense > /dev/null 2>&1; [ $? -eq 2 ] || ok=0
  if [ $ok = 1 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL ink guide topics"; fi
fi

# ink feedback: without --submit it sends nothing and prints the report with the program's
# diagnostics; bad options are usage errors (exit status 2).
if [ -z "$FILTER" ]; then
  ok=1
  "$INK" feedback --kind=diagnostic --title="t" --body="b" --file=tests/errors/immutable.ink --agent=test --json \
    > "$TMP/_fb.json" 2> "$TMP/_fb.err" || ok=0
  grep -q '"submitted": false' "$TMP/_fb.json" || ok=0
  grep -q '"title": "\[diagnostic\] t"' "$TMP/_fb.json" || ok=0
  grep -q 'E0307' "$TMP/_fb.json" || ok=0
  grep -q 'template=ai_feedback.yml' "$TMP/_fb.json" || ok=0
  "$INK" feedback --kind=docs --title=t --body=b --agent="any model" --out="$TMP/_fb.md" > /dev/null || ok=0
  grep -q '^any model$' "$TMP/_fb.md" || ok=0
  "$INK" feedback --kind=nonsense --title=t --body=b > /dev/null 2>&1; [ $? -eq 2 ] || ok=0
  "$INK" feedback --kind=bug --body=b > /dev/null 2>&1; [ $? -eq 2 ] || ok=0
  if [ $ok = 1 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL ink feedback"; head -5 "$TMP/_fb.json" "$TMP/_fb.err"; fi
fi

# ink explain: every "Wrong" example must produce exactly its code, every "Right" example must compile.
if [ -z "$FILTER" ]; then
  bad=0
  for code in $("$INK" explain | grep -o '^  E[0-9]*' | tr -d ' '); do
    "$INK" explain "$code" | tr -d '\r' > "$TMP/_explain.txt"
    grep -q '^Wrong:' "$TMP/_explain.txt" || continue
    sed -n '/^Wrong:/,/^Right:/p' "$TMP/_explain.txt" | grep '^    ' | cut -c5- > "$TMP/_wrong.ink"
    sed -n '/^Right:/,$p' "$TMP/_explain.txt" | grep '^    ' | cut -c5- > "$TMP/_right.ink"
    got=$("$INK" check "$TMP/_wrong.ink" --brief 2>/dev/null | tr -d '\r' | cut -d@ -f1 | sort -u | tr '\n' ' ')
    if [ "$got" != "$code " ]; then bad=$((bad + 1)); echo "FAIL explain $code: wrong example gives [$got]"; fi
    if ! "$INK" check "$TMP/_right.ink" > /dev/null 2>&1; then bad=$((bad + 1)); echo "FAIL explain $code: right example does not compile"; fi
  done
  if [ "$bad" -eq 0 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); fi
fi

rm -rf "$TMP"
echo
echo "$pass passed, $fail failed, $skipped skipped"
[ "$fail" -eq 0 ]
