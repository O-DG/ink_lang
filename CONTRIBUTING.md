# Contributing to Ink

Thank you for helping. This page says how the repository is laid out, how to
build and test it, and what a pull request needs before it is merged.

## Repository layout

| Path | Contents |
|---|---|
| `compiler/*.ink` | The compiler, written in Ink: lexer, parser, checker, C / WebAssembly / JavaScript back ends, formatter, language server, CLI |
| `lib/prelude.ink` | The standard library, written in Ink |
| `runtime/ink_runtime.c` | The native runtime: garbage collector, checked operations, sandbox, threads |
| `bootstrap/ink.c` | The compiler compiled to C: the starting point of every build |
| `docs/` | Reference (`SPEC.md`), one-page guide (`GUIDE.md`), design notes, comparison report |
| `tests/` | Test suites (see below) |
| `tools/` | Embedding of docs and runtime (`embed.ink`), Unicode tables, release packaging (`dist.sh`) |
| `editors/vscode/` | VS Code extension |
| `playground/` | Browser playground running the compiler as WebAssembly |
| `src/`, `bin/ink.js` | Stage-0 JavaScript implementation, kept only to cross-check the compiler. Not needed to build or use Ink |

## Building

You need a POSIX shell (Git Bash on Windows) and either an Ink compiler as the
seed (x86-64 Windows and Linux; a release archive) or a C compiler (`gcc`,
`clang` or `zig cc`; any system).

```sh
INK_SEED=/path/to/ink ./build.sh   # from a seed, no C compiler: native back end
CC="zig cc" ./build.sh             # from bootstrap/ink.c
```

Either way the result must reproduce itself; CI builds both ways and runs the
tests with each compiler.

After changing `docs/SPEC.md`, `docs/GUIDE.md`, `lib/prelude.ink` or
`runtime/ink_runtime.c`, regenerate the embedded copies before building
(`tests/run.sh` fails if they are stale):

```sh
./build/ink build tools/embed.ink --exe -o build/embed && ./build/embed
```

If you change the compiler, the prelude or the runtime, refresh the bootstrap
in the same pull request:

```sh
CC="zig cc" ./build.sh --update-bootstrap
```

## Testing

Every pull request must keep these green. CI runs the first three on Linux and
Windows.

| Command | What it checks |
|---|---|
| `sh tests/run.sh` | Language tests: `tests/cases` (output, traps) and `tests/errors` (diagnostic codes and lines). Set `WASMTIME=/path/to/wasmtime` to run the WebAssembly back end too |
| `sh tests/threads.sh` | Thread stress test, GC stress, panics; `TSAN=1` adds ThreadSanitizer (Linux) |
| `sh tests/lsp.sh ./build/ink` | Language server |
| `sh tests/proc.sh`, `tests/net.sh`, `tests/ffi.sh`, `tests/dev.sh` | Processes, sockets, foreign functions, devices |
| `sh tests/sandbox.sh` | File sandbox escapes |
| `sh tests/sanitize.sh` | The compiler and the tests under ASan and UBSan (Linux) |
| `sh tests/cross.sh` | ARM64, RISC-V 64 and s390x under emulation (Docker) |

Gate on the exit status of the runner, not on its last lines of output.

A bug fix comes with a test that fails without it: a program in `tests/cases`
with its expected output in `//> ` lines, or a program in `tests/errors` with
its expected diagnostics in a `//! CODE@LINE` line.

## Pull requests

1. Branch from `main`; keep one topic per pull request.
2. Write the commit subject in the imperative, at most about 70 characters
   (`chan_recv_any: wait on several channels at once`); explain why in the body.
3. Update `docs/SPEC.md` for any change to the language, `docs/GUIDE.md` if a
   code generator needs to know it, and `CHANGELOG.md` under an
   `Unreleased` heading. Changes that can break existing programs go under
   **Compatibility notes**.
4. Fill in the pull request template: summary, motivation, what changed,
   compatibility, and the commands you ran with their results.

## Feedback from AI agents

Issues labelled `ai-feedback` come from code generators through `ink feedback`
(or the matching issue form). Triage them like other issues, and treat repeated
reports of the same kind as the strongest signal: a `diagnostic` report usually
means a hint should change, a `docs` report that `docs/GUIDE.md` should say more,
and a `missing` or `friction` report is a candidate for the language or library.
Close a report with the pull request that answers it.

## Releases

1. Move the `Unreleased` notes in `CHANGELOG.md` under the new version and
   date; set `VERSION` in `compiler/main.ink`; rebuild with
   `--update-bootstrap`.
2. Merge, then tag the merge commit: `git tag v0.9.0 && git push origin v0.9.0`.
3. The **Release** workflow builds the archives with `tools/dist.sh`, tests the
   Linux build, and opens a draft release whose notes are that version's
   changelog section. Check it, then publish it.

## Design rules

Proposals that add a second way to do something, hide control flow or side
effects, or make one function's meaning depend on code elsewhere will be
declined: these are what make Ink predictable for code generators. Open an
issue to discuss a language change before writing it.
