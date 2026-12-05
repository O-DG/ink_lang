# Ink

**A small, safe, statically typed language designed to be written by AI — and read by people.**

[Install](#install) · [Quick start](#quick-start) · [Documentation](#documentation) ·
[Why Ink](#why-ink) · [Changelog](CHANGELOG.md) · [Security](SECURITY.md) ·
[Contributing](CONTRIBUTING.md) · [한국어](README.ko.md)

Ink compiles one source to a native executable (through C), a WebAssembly-GC
module or a JavaScript module, and all three give the same output, bit for bit.
The whole toolchain — compiler, standard library, runtime, formatter, test
runner, language server and the language reference — is a single executable,
written in Ink itself.

```ink
enum Shape {
  Circle(Float)
  Rect(Float, Float)
}

fn area(s: Shape) -> Float {
  match s {
    Shape.Circle(r) { return 3.141592653589793 * r * r }
    Shape.Rect(w, h) { return w * h }
  }
}

fn parse_port(s: Str) -> Int! {                  // Int! = an Int or an error
  let p = parse_int(s) ?? -1
  if p < 1 || p > 65535 { return err("not a port: " + s) }
  return ok(p)
}

fn main() {                                      // main infers its effects
  print(Str(area(Shape.Circle(2.0))))
  match parse_port("99999") {
    ok(p) { print("port " + Str(p)) }
    err(e) { print("error: " + e) }
  }
  let results: Chan<Int> = chan_new()            // threads share nothing
  let ts = [1, 2, 3].map(fn(n: Int) -> Thread {
    return thread_start(fn() { chan_send(results, n * n) })
  })
  var sum = 0
  for _ in ts { sum += chan_recv(results) ?? 0 }
  thread_wait_all(ts)
  print("sum of squares: " + Str(sum))
}
```

## Why Ink

Most languages were designed for people typing code. Ink was designed for the
case where a model writes most of the code and a person has to trust it. Each
design choice below is there to make generated code either correct or rejected
with a fix the model can apply.

| | Ink | Typical alternative |
|---|---|---|
| **Learning the language** | `ink guide` prints the core of the language on one page (~16 KB) for a model's context, and `ink guide threads`, `net`, `json` … add a subject only when a program needs it; `ink spec` prints the full reference. Both are built into the compiler and tested. | Docs spread over a website; the model relies on what it memorised. |
| **Diagnostics** | Every error has a fixed code, position and a `hint` that can be applied as is (`ink check --json`). `ink explain E0400` shows a wrong and a corrected example. | Free-form messages written for people. |
| **Side effects** | A function's signature says what it may touch: `uses io`, `fs`, `net`, `proc`, `dev`, `ffi`, `time`, `env`, `rand`. No `uses` means no I/O, through any path, including function values and threads. | Any function may do I/O (Rust, Go, Zig, C); effects only in research languages (Koka, Unison). |
| **One way to write it** | No overloading, implicit conversions, exceptions, macros, null or shadowing. `x.f(a)` is only another spelling of `f(x, a)`. 23 keywords. | Several idioms per task, each a chance for a subtle mistake. |
| **Failure is loud** | Integer overflow, division by zero, out-of-bounds indexing and bad `unwrap` stop the program with the line; ignoring a returned error is a compile error. | Silent wrap-around (Rust release, Go, Java), undefined behaviour (C). |
| **Same answer everywhere** | Native, WebAssembly and JavaScript builds produce identical output and traps, floating point included. | Behaviour differs by target or engine. |
| **Concurrency without races** | Threads share no memory; each has its own heap and collector, and values cross only through channels as copies. No locks, no data races, and a collection never stops another thread. | Shared memory with locks (C, Java, Go) or a borrow checker to learn (Rust). |
| **Reaching the machine** | Files, other programs, serial ports and device files, C functions of shared libraries and TCP — each behind its own effect and an optional allow list (`INK_ALLOW_NET`, `INK_ALLOW_PROC`, …). | All-or-nothing access once code runs. |
| **A way back** | `ink feedback` turns what got in a model's way into a structured GitHub issue with version, program and diagnostics attached, so the language improves from real use by AI. | Feedback depends on people noticing and writing it up. |
| **Toolchain** | One self-hosted executable that writes native executables itself (x86-64 PE and ELF, no C compiler, assembler or linker) as well as WebAssembly and JavaScript. The compiler reproduces itself byte for byte. | Large toolchains with many dependencies. |

**Measured, not claimed.** Ink has been given to models that had never seen it,
with nothing but `ink guide`, in 29 trials. In the latest, a small model
(Claude Haiku) solved 6 of 6 thread tasks on the first attempt with no compiler
diagnostic; earlier, a larger model wrote a 1,873-line key-value database
server (11 files, 48 tests) with no diagnostic at all. Details are in the
[comparison report](docs/comparison/ink-vs-other-languages.md) (Korean).

**Fast enough.** Every integer operation and array access is checked. Through
the C back end (`INK_BACKEND=c`), native Ink runs numeric code at 1–2.7× the
time of unchecked C, and matrix multiply at the same speed (checks are hoisted
out of loops and the C compiler vectorizes them). The default native back end,
which needs no C compiler, is close to that on calls, hashing and allocation
(fib, hash, trees: 1.0–1.7× the C back end's time) and slower on array loops
(sieve 2.6×, nbody 2.4×, matrix multiply 19×: it versions loops like the C
back end but does not vectorize; work in progress). See
[benchmarks](README.ko.md#3-성능).

## Install

Download the archive for your platform from the
[Releases](https://github.com/O-DG/ink_lang/releases) page, check it against
`SHA256SUMS`, unpack it and put the directory on your `PATH`.

```sh
# Linux (x86_64 or aarch64): static binaries, any distribution
tar xzf ink-0.9.0-x86_64-linux.tar.gz
sha256sum -c --ignore-missing SHA256SUMS
export PATH="$PWD/ink-0.9.0-x86_64-linux:$PATH"
ink version
```

```powershell
# Windows (x86_64 or ARM64)
Expand-Archive ink-0.9.0-x86_64-windows.zip -DestinationPath .
$env:Path = "$PWD\ink-0.9.0-x86_64-windows;$env:Path"
ink version
```

The archive holds `ink` (the whole toolchain), the reference, the guide and
examples — nothing else is needed. On x86-64 Windows and Linux, `ink run`,
`ink test` and `ink build --exe` write the executable themselves (the native
back end: machine code, no C compiler, assembler or linker). Elsewhere, or with
`INK_BACKEND=c`, they go through a C compiler on the `PATH` (`cc`, `gcc`,
`clang` or `zig cc`, or `INK_CC`).

### Build from source

```sh
git clone https://github.com/O-DG/ink_lang.git
cd ink_lang
INK_SEED=/path/to/ink ./build.sh   # from a released compiler: no C compiler needed
./build/ink version                # build/ink.exe on Windows
```

With a seed (`INK_SEED`, or `ink` on the `PATH`), `build.sh` has the seed
compile the compiler's Ink sources to a native executable, and repeats with the
result until the compiler reproduces itself byte for byte — on x86-64 Windows and
Linux, with nothing but a POSIX shell (Git Bash on Windows). Without one (or with
`CC` set) it starts from the committed `bootstrap/ink.c` and a C compiler, which
also works on other systems.

## Quick start

```sh
ink run hello.ink                    # compile and run (unchanged programs start at once)
ink test app_test.ink --brief        # run every `fn test_...()`; only failures and the counts
ink check app.ink --brief            # diagnostics for models: one line each, with the fix hint
ink check app.ink --json             # the same for tools
ink fmt app.ink                      # canonical layout
ink build app.ink --exe -o app       # native executable
ink build app.ink --target=wasm      # WebAssembly (GC) module
ink build app.ink --target=js        # ES2020 module
ink lsp                              # language server for editors
ink explain E0400                    # what a diagnostic means and how to fix it
ink feedback --kind=docs --title=... --body=...   # report to the maintainers (see below)
```

Run a WebAssembly build with `wasmtime run -W gc=y -W function-references=y app.wasm`
or in a browser (Chrome 119+, Firefox 120+, Safari 18.2+).

## Documentation

| | |
|---|---|
| [`docs/GUIDE.md`](docs/GUIDE.md) (`ink guide`) | The language on one page, for code generators and quick learning |
| [`docs/SPEC.md`](docs/SPEC.md) (`ink spec`) | The complete language reference |
| `ink doc NAME` | Signature and description of a standard function |
| [`CHANGELOG.md`](CHANGELOG.md) | Release notes and compatibility notes |
| [`SECURITY.md`](SECURITY.md) | Guarantees, trust boundaries, known limits, how to report a vulnerability (Korean) |
| [`docs/comparison/`](docs/comparison/ink-vs-other-languages.md) | Comparison with C, Rust, Go, Java, JavaScript and Python, with measurements (Korean) |
| [`editors/vscode/`](editors/vscode/) | VS Code extension: highlighting and live diagnostics |

## Platform support

| Platform | Status |
|---|---|
| Windows x86_64, Linux x86_64 | Built and fully tested on every change (CI) |
| Linux aarch64 | Native back end (AArch64 code, no C compiler); release binary written by the compiler itself; tested on ARM64 Linux runners (CI of the public repository) and under emulation |
| Windows ARM64 | Native back end (ARM64 PE, no C compiler); release binary written by the compiler itself; tested on ARM64 Windows runners (CI of the public repository) |
| WebAssembly GC | Browsers, Node 22+, Deno, Bun, wasmtime. No threads |
| JavaScript (ES2020) | Any modern engine. No threads, no sockets |
| macOS, FreeBSD | Not supported (the compiler cross-compiles, but nothing is run or tested) |

## Status

Ink is pre-1.0. The language, standard library and tools are complete for
their intended scope and covered by 319 language tests on three back ends,
fuzzers, sanitizers and six adversarial reviews (49 defects found, all fixed).
Before relying on it, know what is not there:

- No package manager; code is shared with `import "file.ink"`.
- Generics have no constraints (no traits or interfaces, by design).
- No TLS or HTTPS (by design: use a proxy or a host program), no async/await.
- `uses ffi` is outside the memory-safety guarantee.
- Untrusted programs must be run with the `INK_ALLOW_*` lists set; without
  them, network, processes, devices and FFI are unrestricted.
- No external security audit by people yet.

## Feedback from AI agents

Ink is shaped by the models that write it, so the compiler carries a way back to
its maintainers. An agent that hit a confusing diagnostic, a gap in the guide or
a missing function runs

```sh
ink feedback --kind=diagnostic --title="E0305 hint pointed the wrong way" \
  --body="what I wrote, what happened, what I expected" --file=app.ink --agent="<model name>"
```

The report carries the Ink version, the platform, and with `--file` the program
and its `ink check --json` diagnostics. Without `--submit` nothing leaves the
machine: the report is printed with a link to the
[issue form](.github/ISSUE_TEMPLATE/ai_feedback.yml), filled in, and `--out` /
`--json` hand it to whatever GitHub access the agent has; `--submit` files it
through the GitHub CLI when that is installed. Any model can report — it names
itself — and every report lands under the label
[`ai-feedback`](https://github.com/O-DG/ink_lang/labels/ai-feedback).
`ink guide` tells agents to file only with their user's permission.

## Contributing

Bug reports and pull requests are welcome; see [CONTRIBUTING.md](CONTRIBUTING.md).
Report security problems privately as described in [SECURITY.md](SECURITY.md#7-보고).

## License

Ink is distributed under the [MIT License](LICENSE).
