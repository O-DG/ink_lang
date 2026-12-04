#!/bin/sh
# Tests the `proc` effect (running other programs), env_get, and the commands built
# on it: `ink run` and `ink test`; also `ink guide` and `ink doc`.
# Needs ./build/ink and a C compiler.
#
#   CC="zig cc" tests/proc.sh      exit status: 0 ok, 1 failed
cd "$(dirname "$0")/.."
CC="${CC:-cc}"
LIBS="-lm"
EXE=""
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) LIBS=""; EXE=".exe" ;; esac
TMP="${TMPDIR:-/tmp}/ink-proc-$$"
mkdir -p "$TMP"
trap 'rm -rf "$TMP" "${TMPDIR:-/tmp}"/ink-run-*' EXIT
fail=0

# NATIVE=1: the same programs from the native back end (processes in lib/native.ink);
# only the part up to the commands built on processes is run then
for name in parent child background; do
  if [ "${NATIVE:-0}" = 1 ]; then
    "${INK:-./build/ink}" build tests/proc/$name.ink --target=native -o "$TMP/$name$EXE" > /dev/null || { echo "proc: native build failed ($name)"; exit 1; }
    continue
  fi
  ./build/ink build tests/proc/$name.ink -o "$TMP/$name.c" > /dev/null || { echo "proc: ink build failed ($name)"; exit 1; }
  $CC -O1 -ffp-contract=off -o "$TMP/$name$EXE" "$TMP/$name.c" $LIBS > "$TMP/cc.log" 2>&1 || { echo "proc: C compiler failed ($name)"; grep -i error "$TMP/cc.log" | head -5; exit 1; }
done
# a relative name: the same text in the argument and in the allow list on every shell
ROOT=$(pwd)
cd "$TMP"
CHILD="./child$EXE"

# an empty INK_ALLOW_PROC allows nothing
(INK_ALLOW_PROC=""; export INK_ALLOW_PROC; "./parent$EXE" "$CHILD") 2>&1 | tr -d '\r' > denied.txt
if [ "$(grep -c 'not allowed (the program is not listed in INK_ALLOW_PROC)' denied.txt)" -ne 9 ] || grep -q 'status [0-9]' denied.txt; then
  echo "proc: programs ran with an empty INK_ALLOW_PROC"; head -5 denied.txt; fail=1
fi
INK_ALLOW_PROC="something-else,$CHILD.not" "./parent$EXE" "$CHILD" 2>&1 | tr -d '\r' > denied2.txt
if grep -q 'status [0-9]' denied2.txt; then echo "proc: a program outside the list ran"; fail=1; fi

# programs in the background: side by side, input, running / stop, a short wait, 16 at most
got=$( (unset INK_ALLOW_PROC; "./background$EXE" "$CHILD") 2>&1 | tr -d '\r')
want="<first> <second> 0 0
SHOUT
true false true
true
true true
16 2 <after>"
if [ "$got" != "$want" ]; then echo "proc: background programs printed: $got"; fail=1; fi
# the allow list covers proc_start as well
got=$( (INK_ALLOW_PROC=""; export INK_ALLOW_PROC; "./background$EXE" "$CHILD") 2>&1 | tr -d '\r' | head -1)
case "$got" in *"not allowed"*) ;; *) echo "proc: proc_start ran with an empty INK_ALLOW_PROC: $got"; fail=1 ;; esac

# without INK_ALLOW_PROC there is no restriction
(unset INK_ALLOW_PROC; "./parent$EXE" "$CHILD") 2>&1 | tr -d '\r' | sed "s|$CHILD|CHILD|g" | grep -v '^env: ' > got0.txt
if ! grep -v '^env: ' "$ROOT/tests/proc/expected.txt" | cmp -s - got0.txt; then echo "proc: output differs without INK_ALLOW_PROC"; fail=1; fi

# listed: arguments arrive unchanged, input and output pass through, a timeout stops the program
INK_TEST_VALUE="value 1" INK_ALLOW_PROC="first,$CHILD,$CHILD-does-not-exist" "./parent$EXE" "$CHILD" 2>&1 | tr -d '\r' | sed "s|$CHILD|CHILD|g" > got.txt
if ! cmp -s "$ROOT/tests/proc/expected.txt" got.txt; then echo "proc: output differs"; diff "$ROOT/tests/proc/expected.txt" got.txt | head -10; fail=1; fi
INK_ALLOW_PROC="*" "./parent$EXE" "$CHILD" 2>&1 | tr -d '\r' | sed "s|$CHILD|CHILD|g" | grep -v '^env: ' > got2.txt
if ! grep -v '^env: ' "$ROOT/tests/proc/expected.txt" | cmp -s - got2.txt; then echo "proc: output differs with INK_ALLOW_PROC=*"; fail=1; fi

cd "$ROOT"
if [ "${NATIVE:-0}" = 1 ]; then
  if [ $fail -eq 0 ]; then echo "proc (native): ok"; fi
  exit $fail
fi
# programs without `proc` contain no process code; other targets reject `proc`
./build/ink build tests/cases/arith.ink -o "$TMP/plain.c" > /dev/null
if grep -q '^#define INK_USE_PROC' "$TMP/plain.c"; then echo "proc: process code enabled in a program without proc"; fail=1; fi
if ! grep -q '^#define INK_USE_PROC' "$TMP/parent.c"; then echo "proc: process code missing in a program with proc"; fail=1; fi
# the other targets accept the code (there proc_run always returns an error)
for target in wasm js; do
  if ! ./build/ink build tests/proc/parent.ink --target=$target -o "$TMP/x.out" > "$TMP/t.log" 2>&1; then echo "proc: parent.ink must build for --target=$target"; head -3 "$TMP/t.log"; fail=1; fi
done
if [ -n "$WASMTIME" ]; then
  ./build/ink build tests/proc/parent.ink --target=wasm -o "$TMP/parent.wasm" > /dev/null
  "$WASMTIME" run -W gc=y -W function-references=y "$TMP/parent.wasm" ./child 2>&1 | tr -d '\r' > "$TMP/wasm.txt"
  if [ "$(grep -c 'not available here' "$TMP/wasm.txt")" -ne 10 ] || grep -q 'status [0-9]' "$TMP/wasm.txt"; then echo "proc: WebAssembly must report that programs cannot be run"; head -3 "$TMP/wasm.txt"; fail=1; fi
fi

# ink run: compile and run in one step, exit status and arguments passed on, second run from the cache
cat > "$TMP/hello.ink" <<'INK'
fn main() uses io, env {
  let a = args()
  print("hello " + Str(len(a) - 1))
  match read_line() {
    some(l) { print("in: " + l) }
    none { print("no input") }
  }
  if len(a) > 1 { exit(parse_int(a[1]) ?? 9) }
}
INK
for round in 1 2; do
  got=$(echo typed | INK_CC="$CC" ./build/ink run "$TMP/hello.ink" 5 "two words" 2>&1 | tr -d '\r'; echo "status $?")
  # the status of the pipeline's last command is tr's: ask again without the pipe
  echo typed | INK_CC="$CC" ./build/ink run "$TMP/hello.ink" 5 > /dev/null 2>&1; st=$?
  want="hello 2
in: typed
status 0"
  if [ "$got" != "$want" ] || [ "$st" -ne 5 ]; then echo "proc: ink run (round $round) printed: $got (exit status $st)"; fail=1; fi
done
printf 'fn main() uses io { print(1) }\n' > "$TMP/bad.ink"
INK_CC="$CC" ./build/ink run "$TMP/bad.ink" > "$TMP/bad.log" 2>&1; st=$?
if [ "$st" -ne 1 ] || ! grep -q 'E0300' "$TMP/bad.log"; then echo "proc: ink run must report compile errors (exit status 1)"; fail=1; fi
INK_CC="ink-no-such-compiler" ./build/ink run "$TMP/bad2.ink" > "$TMP/none.log" 2>&1; st=$?
if [ "$st" -ne 2 ]; then echo "proc: ink run of a missing file must exit with status 2"; fail=1; fi

# ink test: one process per test_ function; traps, panics, error results and timeouts fail
INK_CC="$CC" ./build/ink test tests/tools/sample_test.ink --timeout=1 > "$TMP/test.txt" 2>&1; st=$?
tr -d '\r' < "$TMP/test.txt" > "$TMP/test2.txt"
if [ "$st" -ne 1 ]; then echo "proc: ink test with failing tests must exit with status 1 (got $st)"; fail=1; fi
for want in "ok    test_even" "ok    test_result_ok" "FAIL  test_result_err: the test returned an error: odd: 7" "FAIL  test_trap: runtime error: index out of bounds at line 15" "      output: about to fail" "FAIL  test_assert: runtime error: panic at line 18: arithmetic" "FAIL  test_slow: timed out after 1 s" "2 passed, 4 failed"; do
  if ! grep -qF "$want" "$TMP/test2.txt"; then echo "proc: ink test: missing '$want'"; cat "$TMP/test2.txt"; fail=1; fi
done
INK_CC="$CC" ./build/ink test tests/tools/sample_test.ink --timeout=1 --json 2>&1 | tr -d '\r' > "$TMP/test.json"
for want in '"passed": 2' '"failed": 4' '{ "name": "test_trap", "ok": false, "status": 3, "error": "runtime error: index out of bounds at line 15", "path": "", "output": "about to fail\n" }'; do
  if ! grep -qF "$want" "$TMP/test.json"; then echo "proc: ink test --json: missing '$want'"; fail=1; fi
done
# `try` in main: the error text on standard error, status 1
INK_CC="$CC" ./build/ink run tests/tools/main_try_fail.ink > "$TMP/mt.out" 2> "$TMP/mt.err"; st=$?
if [ "$st" -ne 1 ]; then echo "proc: try in main must end with status 1 (got $st)"; fail=1; fi
if [ "$(tr -d '' < "$TMP/mt.out")" != "before" ]; then echo "proc: try in main printed: $(cat "$TMP/mt.out")"; fail=1; fi
if ! grep -qF "error: odd number 5" "$TMP/mt.err"; then echo "proc: try in main: missing the error text"; cat "$TMP/mt.err"; fail=1; fi

# a test starts its own executable in another role (the file's main); net_read_line; proc_wait_any
got=$(INK_CC="$CC" ./build/ink test tests/tools/role_test.ink 2>&1 | tr -d '' | tail -1)
if [ "$got" != "4 passed, 0 failed" ]; then echo "proc: roles under ink test printed: $got"; INK_CC="$CC" ./build/ink test tests/tools/role_test.ink 2>&1 | head -8; fail=1; fi

# `ink build --exe` gives a file that can be run as it is (also where that needs a mode bit)
INK_CC="$CC" ./build/ink build tests/tools/entry_test.ink --exe -o "$TMP/built_app$EXE" > /dev/null 2>&1
got=$("$TMP/built_app$EXE" 2>&1 | tr -d '\r')
if [ "$got" != "main is not run by ink test" ]; then echo "proc: the executable of ink build --exe printed: $got"; fail=1; fi

# main and test functions without `uses`: the same answer from check, test and run
got=$(INK_CC="$CC" ./build/ink test tests/tools/entry_test.ink 2>&1 | tr -d '' | tail -1)
if [ "$got" != "2 passed, 0 failed" ]; then echo "proc: ink test of entry points without uses printed: $got"; fail=1; fi
got=$(INK_CC="$CC" ./build/ink run tests/tools/entry_test.ink 2>&1 | tr -d '')
if [ "$got" != "main is not run by ink test" ]; then echo "proc: ink run of entry_test printed: $got"; fail=1; fi
INK_CC="$CC" ./build/ink test tests/cases/arith.ink > /dev/null 2>&1; st=$?
if [ "$st" -ne 2 ]; then echo "proc: ink test of a file without tests must exit with status 2 (got $st)"; fail=1; fi

# several files, one of them missing and one not compiling: the JSON stays one valid array and the rest is tested
printf 'fn test_one() { assert(1 + 1 == 2, "add") }\n' > "$TMP/m_ok_test.ink"
INK_CC="$CC" ./build/ink test "$TMP/m_ok_test.ink" "$TMP/bad.ink" "$TMP/m_missing.ink" "$TMP/m_ok_test.ink" --json > "$TMP/many.json" 2> /dev/null; st=$?
tr -d '\r' < "$TMP/many.json" > "$TMP/many2.json"
if [ "$st" -ne 2 ] || [ "$(head -c 1 "$TMP/many2.json")" != "[" ] || [ "$(tail -n 1 "$TMP/many2.json")" != "]" ] || [ "$(grep -c '"passed": 1' "$TMP/many2.json")" -ne 2 ] || ! grep -q '"diagnostics"' "$TMP/many2.json" || ! grep -q '"error": "cannot read' "$TMP/many2.json"; then
  echo "proc: ink test with a broken file among several (exit status $st)"; head -20 "$TMP/many2.json"; fail=1
fi
./build/ink check "$TMP/m_missing.ink" --json 2> /dev/null | tr -d '\r' | grep -q '"error": "cannot read' || { echo "proc: ink check --json of a missing file must print JSON"; fail=1; }

# list_dir: sorted names, directories marked, nothing outside the directory
mkdir -p "$TMP/ld/sub" && : > "$TMP/ld/b.txt" && : > "$TMP/ld/a.txt"
cat > "$TMP/ld/ld.ink" <<'INK'
fn main() uses io, fs {
  print(join(unwrap(list_dir(".")), " "))
  match list_dir("..") {
    ok(_) { print("outside: listed") }
    err(_) { print("outside: refused") }
  }
  match list_dir("nope") {
    ok(_) { print("missing: listed") }
    err(e) { print(e) }
  }
}
INK
got=$(cd "$TMP/ld" && INK_CC="$CC" "$ROOT/build/ink" run ld.ink 2>&1 | tr -d '\r')
want="a.txt b.txt ld.ink sub/
outside: refused
list_dir: cannot list 'nope': no such directory"
if [ "$got" != "$want" ]; then echo "proc: list_dir printed: $got"; fail=1; fi

# files in pieces: lines with both line ends, a last line without one, 20,000 lines written and read back
cat > "$TMP/ld/fh.ink" <<'INK'
fn main() uses io, fs {
  let w = unwrap(file_open("fh.txt", "w"))
  let _ = unwrap(file_write(w, "first line\nsecond\r\n\nlast without end"))
  file_close(w)
  let r = unwrap(file_open("fh.txt", "r"))
  let got: [Str] = []
  while true {
    match file_read_line(r) {
      some(line) { push(got, "[" + line + "]") }
      none { break }
    }
  }
  file_close(r)
  print(join(got, ""))
  let big = unwrap(file_open("fh_big.txt", "w"))
  for i in 0..20000 { let _ = unwrap(file_write(big, "row " + Str(i) + "\n")) }
  file_close(big)
  let a = unwrap(file_open("fh_big.txt", "a"))
  let _ = unwrap(file_write(a, "row 20000\n"))
  file_close(a)
  let lines = unwrap(file_open("fh_big.txt", "r"))
  var count = 0
  var sum = 0
  while true {
    match file_read_line(lines) {
      some(line) {
        count += 1
        sum += unwrap(parse_int(substr(line, 4, len(line))))
      }
      none { break }
    }
  }
  file_close(lines)
  let chunks = unwrap(file_open("fh_big.txt", "r"))
  var bytes = 0
  var piece = file_read(chunks, 5000)
  while len(piece) > 0 {
    bytes += len(piece)
    piece = file_read(chunks, 5000)
  }
  file_close(chunks)
  print(Str(count) + " " + Str(sum) + " " + Str(bytes))
  match file_open("fh_missing.txt", "r") {
    ok(_) { print("opened") }
    err(e) { print(e) }
  }
}
INK
got=$(cd "$TMP/ld" && INK_CC="$CC" "$ROOT/build/ink" run fh.ink 2>&1 | tr -d '\r')
want="[first line][second][][last without end]
20001 200010000 188900
file_open: cannot open 'fh_missing.txt': no such file"
if [ "$got" != "$want" ]; then echo "proc: file handles printed: $got"; fail=1; fi

# memory_bytes / memory_peak_bytes in a native program
got=$(INK_CC="$CC" ./build/ink run tests/tools/memory.ink 2>&1 | tr -d '\r')
if [ "$got" != "true true true 20000" ]; then echo "proc: memory statistics printed: $got"; fail=1; fi

# make_dir / remove_dir: nested, existing, missing parent, not empty, a file, paths outside
got=$(INK_CC="$CC" ./build/ink run tests/tools/dir_ops.ink 2>&1 | tr -d '\r')
want="make: ok
again: make_dir: cannot make 'do_dir': it exists already
nested: ok
no parent: make_dir: cannot make 'do_none/inner': the directory above it does not exist
outside: make_dir: cannot make '../do_outside': the path leaves the directory the program may use
inner/ 4
not empty: remove_dir: cannot remove 'do_dir/inner': the directory is not empty
a file: remove_dir: cannot remove 'do_dir/inner/f.txt': it is not a directory
inner: ok
outer: ok
gone: remove_dir: cannot remove 'do_dir': no such directory
up: remove_dir: cannot remove '..': the path leaves the directory the program may use
false"
if [ "$got" != "$want" ]; then echo "proc: directory operations printed: $got"; fail=1; fi
rm -rf do_dir
# file_open "x" (create only: the second create fails) and file_seek
got=$(INK_CC="$CC" ./build/ink run tests/tools/file_excl.ink 2>&1 | tr -d '')
want="file_open: cannot open 'fx_lock.txt': it exists already
29
0123
abcdef
second line
01 true
[]
true"
if [ "$got" != "$want" ]; then echo "proc: exclusive create / seek printed: $got"; fail=1; fi
rm -f fx_lock.txt

# file_with: the file is closed after the body, also after 200 bodies that return an error
got=$(INK_CC="$CC" ./build/ink run tests/tools/file_with.ink 2>&1 | tr -d '')
want="3 12
200 true
written"
if [ "$got" != "$want" ]; then echo "proc: file_with printed: $got"; fail=1; fi
rm -f fw_a.txt fw_b.txt fw_c.txt

# walk_dir (recursive, files only) and path_join
got=$(INK_CC="$CC" ./build/ink run tests/tools/walk_dir.ink 2>&1 | tr -d '')
want="wd_top/a.txt wd_top/b.txt wd_top/sub/c.txt wd_top/sub/deep/d.txt
0 a/b a/b b a"
if [ "$got" != "$want" ]; then echo "proc: walk_dir printed: $got"; fail=1; fi
rm -rf wd_top

# a closed file gives nothing, also not what was read ahead
got=$(INK_CC="$CC" ./build/ink run tests/tools/file_closed.ink 2>&1 | tr -d '\r')
want="line1
<none> []
5 <none>"
if [ "$got" != "$want" ]; then echo "proc: reading a closed file printed: $got"; fail=1; fi
rm -f fc_two.txt

# rename_file target names, no empty file left by a failed rename
got=$(INK_CC="$CC" ./build/ink run tests/tools/rename_names.ink 2>&1 | tr -d '\r')
want="true true A c.txt
true false
again"
if [ "$got" != "$want" ]; then echo "proc: rename names printed: $got"; fail=1; fi
rm -rf rn_dir

# file_flush / file_sync make written data visible without closing
got=$(INK_CC="$CC" ./build/ink run tests/tools/file_flush.ink 2>&1 | tr -d '')
want="0 4 8 true true
true"
if [ "$got" != "$want" ]; then echo "proc: file_flush printed: $got"; fail=1; fi
rm -f ff_log.txt

# remove_tree, dir_exists, process_id
got=$(INK_CC="$CC" ./build/ink run tests/tools/tree_ops.ink 2>&1 | tr -d '')
want="true true false false false
true false true true
true"
if [ "$got" != "$want" ]; then echo "proc: tree operations printed: $got"; fail=1; fi
rm -rf rt_top
# a link to a directory outside is not a way out (symbolic link; skipped where one cannot be made)
mkdir -p "$TMP/do_target"
if ln -s "$TMP/do_target" do_link 2>/dev/null && [ -L do_link ]; then
  cat > "$TMP/dl.ink" <<'INK'
fn main() {
  print(Str(is_err(make_dir("do_link/x"))) + " " + Str(is_err(remove_dir("do_link"))))
  // listing must not follow the link either: bare, with a slash, with a dot, and below it
  print(Str(is_err(list_dir("do_link"))) + " " + Str(is_err(list_dir("do_link/"))) + " " + Str(is_err(list_dir("do_link/."))) + " " + Str(is_err(list_dir("do_link/sub"))) + " " + Str(is_err(walk_dir("do_link/"))) + " " + Str(dir_exists("do_link/sub")))
}
INK
  mkdir -p "$TMP/do_target/sub"
  got=$(INK_CC="$CC" ./build/ink run "$TMP/dl.ink" 2>&1 | tr -d '\r')
  want="true true
true true true true true false"
  if [ "$got" != "$want" ]; then echo "proc: directory through a link printed: $got"; fail=1; fi
  if [ -e "$TMP/do_target/x" ]; then echo "proc: a directory was made outside through a link"; fail=1; fi
fi
rm -rf do_link

# file_size, rename_file (replacing an existing file, refusing a path outside), words
got=$(INK_CC="$CC" ./build/ink run tests/tools/file_ops.ink 2>&1 | tr -d '\r')
want="5 11 true
true false hello
true false hello
true true true
one|two|three|four 0 0"
if [ "$got" != "$want" ]; then echo "proc: file operations printed: $got"; fail=1; fi
rm -f fo_a.txt fo_b.txt fo_c.txt fo_d.txt

# remove_file: a file goes, a directory and a path outside do not
cat > "$TMP/ld/rm.ink" <<'INK'
fn show(path: Str) uses io, fs {
  match remove_file(path) {
    ok(_) { print("removed " + path) }
    err(e) { print(e) }
  }
}
fn main() uses io, fs {
  let _ = unwrap(write_file("rm_me.txt", "x"))
  show("rm_me.txt")
  print(Str(file_exists("rm_me.txt")))
  show("rm_me.txt")
  show("sub")
  show("../outside.txt")
}
INK
got=$(cd "$TMP/ld" && INK_CC="$CC" "$ROOT/build/ink" run rm.ink 2>&1 | tr -d '\r')
want="removed rm_me.txt
false
remove_file: cannot remove 'rm_me.txt': no such file
remove_file: cannot remove 'sub': it is a directory
remove_file: cannot remove '../outside.txt': the path leaves the directory the program may use"
if [ "$got" != "$want" ]; then echo "proc: remove_file printed: $got"; fail=1; fi

# ink guide: its example program and its test must be valid Ink; ink doc finds built-ins
./build/ink guide | tr -d '\r' | awk '/^```ink$/ { n++; on = 1; next } /^```$/ { on = 0 } on && n == 1' > "$TMP/guide.ink"
echo 'fn util_id(x: Int) -> Int { return x }' > "$TMP/util.ink"
if ! ./build/ink check "$TMP/guide.ink" > "$TMP/guide.log" 2>&1; then echo "proc: the example of ink guide does not compile"; head -5 "$TMP/guide.log"; fail=1; fi
{ awk '/^fn main\(\)/ { exit } { print }' "$TMP/guide.ink"; ./build/ink guide | tr -d '\r' | awk '/^```ink$/ { n++; on = 1; next } /^```$/ { on = 0 } on && n == 2'; } > "$TMP/guide_test.ink"
if ! INK_CC="$CC" ./build/ink test "$TMP/guide_test.ink" 2>&1 | grep -q '^2 passed, 0 failed'; then echo "proc: the test of ink guide does not pass"; fail=1; fi
if ! ./build/ink doc pow | grep -q '^sin(x)\|pow(x, y)'; then echo "proc: ink doc pow"; fail=1; fi
if ./build/ink doc min | grep -q 'fmin'; then echo "proc: ink doc min must not list fmin"; fail=1; fi
./build/ink doc ink_no_such_function > /dev/null 2>&1; st=$?
if [ "$st" -ne 2 ]; then echo "proc: ink doc of an unknown name must exit with status 2"; fail=1; fi

[ "$fail" -eq 0 ] && echo "proc: ok"
exit $fail
