#!/bin/sh
# Drives `ink lsp` through a scripted session and checks its answers.
# Usage: tests/lsp.sh /path/to/ink   (exit status 0 = ok)
INK="$1"
TMP="${TMPDIR:-/tmp}/ink-lsp-$$"
mkdir -p "$TMP"
trap 'rm -rf "$TMP"' EXIT

msg() { n=$(printf '%s' "$1" | wc -c | tr -d ' '); printf 'Content-Length: %d\r\n\r\n%s' "$n" "$1"; } # byte length

{
  msg '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{}}}'
  msg '{"jsonrpc":"2.0","method":"initialized","params":{}}'
  # a file with one type error on line 2 (0-based line 1)
  msg '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///tmp/ink%20lsp/a.ink","languageId":"ink","version":1,"text":"fn main() uses io {\n  let x: Float = 1\n  print(\"café \\\"q\\\"\")\n}\n"}}}'
  # the corrected text
  msg '{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///tmp/ink%20lsp/a.ink","version":2},"contentChanges":[{"text":"fn main() uses io {\n  let x: Float = 1.0\n}\n"}]}}'
  msg '{"jsonrpc":"2.0","id":"h1","method":"textDocument/hover","params":{}}'
  # positions are UTF-16 code units: the error is after a wide and an astral character
  msg '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///tmp/u.ink","text":"fn main() uses io { print(\"한😀\" + 1) }"}}}'
  msg 'this is not json'
  msg '{"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":"file:///tmp/ink%20lsp/a.ink"}}}'
  msg '{"jsonrpc":"2.0","id":2,"method":"shutdown"}'
  msg '{"jsonrpc":"2.0","method":"exit"}'
} > "$TMP/in.txt"

"$INK" lsp < "$TMP/in.txt" > "$TMP/out.txt" 2> "$TMP/err.txt"; status=$?
tr -d '\r' < "$TMP/out.txt" > "$TMP/out"
fail=0
expect() { if ! grep -qF "$1" "$TMP/out"; then echo "lsp: missing in output: $1"; fail=1; fi; }
[ "$status" -eq 0 ] || { echo "lsp: exit status $status"; fail=1; }
expect '"id":1,"result":{"capabilities":{"textDocumentSync":1}'
expect '"diagnostics":[{"range":{"start":{"line":1,"character":17},"end":{"line":1,"character":18}},"severity":1,"code":"E0300","source":"ink","message":"type mismatch: expected Float, found Int'
expect '"uri":"file:///tmp/ink%20lsp/a.ink","diagnostics":[]}'
expect '"id":"h1","error":{"code":-32601'
expect '"uri":"file:///tmp/u.ink","diagnostics":[{"range":{"start":{"line":0,"character":34}'
expect '"error":{"code":-32700'
expect '"id":2,"result":null'
# every message is framed: the announced lengths add up to the whole output
want=$(grep -a -o 'Content-Length: [0-9]*' "$TMP/out.txt" | awk '{ n += $2 + length($0) + 4 } END { print n }')
got=$(wc -c < "$TMP/out.txt" | tr -d ' ')
[ "$want" = "$got" ] || { echo "lsp: framing: lengths give $want bytes, output has $got"; fail=1; }
[ "$fail" -eq 0 ] || { echo "--- output"; cat "$TMP/out"; echo; cat "$TMP/err.txt"; }
exit $fail
