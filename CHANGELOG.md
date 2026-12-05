# Changelog

All notable changes to Ink are listed here, newest first. Each release has the
same sections: **Language**, **Library**, **Compiler and tools**, **Runtime**,
**Compatibility notes** (anything that can change the meaning of an existing
program or stop it from compiling) and **Verification**.

Ink follows [semantic versioning](https://semver.org/) in its 0.x form: a minor
release (0.7 → 0.8) may change the language; a patch release (0.8.0 → 0.8.1)
adds library functions and fixes bugs, and changes meaning only to close a hole.

## Unreleased

### Fewer tokens for models
- `ink test --brief` prints only the failed tests and one line of counts per
  file. For 40 passing tests that is 11 tokens, against 247 for the default
  output and 1359 for `--json`, which `ink guide` recommended until now; it now
  recommends `--brief`.
- Usability trial 30 (a small model that had never seen Ink, with `ink guide`
  only): word frequencies, matrix multiplication and a tested stack each
  worked at the first check and run, with no diagnostic. What it missed is now
  documented: `ink explain E0201` covers a function named like a built-in one
  (`push`), the guide says that `read_line` drops the line end and that
  `fmt_float` rounds halves away from zero.

### Native code speed
- ARM64: four more registers for local variables (x24-x27, which nothing else
  uses and C code keeps), so up to eight integer locals stay in registers; the
  collector scans them as roots. x86-64 code is unchanged byte for byte. The
  ARM64 CI job now prints the benchmarks of real hardware.

## 0.11.2 — 2026-12-05

### Compiler and tools
- C functions of shared libraries (`uses ffi`) on ARM64 too: Linux programs
  are linked dynamically by `/lib/ld-linux-aarch64.so.1` (R_AARCH64_GLOB_DAT),
  and calls use the AArch64 C convention on the system's stack, which a new
  thread now keeps 64 KiB apart from ours.
- Native code: inside the unchecked version of a versioned loop, element
  accesses also skip the array's own null and bounds checks (the range test
  before the loop proved them): matmul 56 → 47 ms. Checked by
  `tests/loopfuzz2.mjs` (300 more random programs, 0 mismatches).

## 0.11.1 — 2026-12-05

The first release of the 0.11 line (the v0.11.0 tag made no release: its
workflow file was invalid): the fixes below and everything of 0.11.0.

### Fixes
- Threads with large objects could corrupt each other's heap, about once in a
  hundred runs of a stress test on Windows: a new page got its kind before its
  owner, so the thread that had owned it before could, in that moment, take it
  for one of its own dead large objects and free it. The owner is now written
  first and read last (with a memory barrier on ARM64), and freeing a large
  object holds the page lock. A stress test of 720 runs that failed 1% of the
  time now passes every time.
- The Release workflow file contained a stray carriage return.

### 0.11.0 (tagged, not released)

**No C anywhere in the toolchain.** Windows on ARM64 joins x86-64 Windows and
Linux and ARM64 Linux: the native back end writes ARM64 PE executables, so all
four release compilers are written by the compiler itself and the Release
workflow no longer installs a C compiler. `bootstrap/ink.c` and the C back end
remain only for other systems.

### Compiler and tools
- ARM64 PE output: relocatable images (Windows on ARM loads no others; the code
  is position independent), Windows calls with the ARM64 convention (x0..x7,
  stack arguments, the system's stack pointer), keeping the registers x64
  Windows keeps and ARM64 Windows does not (RSI, RDI, XMM6, XMM7), our stack
  1 MiB below the system's, callbacks taking their argument in x0, and the
  ARM64 `CONTEXT` layout in crash reports.
- AArch64: unsigned 64-bit multiplication into RDX:RAX; the Windows monotonic
  clock without a 128-bit division.
- On ARM64 Windows runners (CI of the public repository): the ARM64 compiler
  builds itself without C and reproduces itself; all native tests pass, also
  collecting at every allocation, with threads, processes, sockets and the
  file sandbox. `PROCESSOR_ARCHITECTURE` selects ARM64 code by default.

## 0.10.0 — 2026-12-05

**ARM64 Linux without C.** The native back end writes AArch64 code too
(`--arch=arm64`, the default on an ARM64 machine): `ink run`, `ink test` and
`ink build --exe` need no C compiler on ARM64 Linux, the aarch64-linux release
compiler is written by the compiler itself, and `./build.sh` builds it from a
seed there. Only the Windows ARM64 release is still compiled from C.

### Compiler and tools
- `compiler/a64.ink`: AArch64 encodings of the instructions the translator and
  the runtime use. The same generators (xgen, xrt, xgc, xthr) make both
  architectures: x86 registers live in fixed AArch64 registers, the stack
  pointer is emulated in x28 so frames and call paths are unchanged, and flags
  are mapped by what set them. Checked byte for byte against an assembler.
- `compiler/xa64.ink`: the runtime's x86-64 Linux system calls are mapped to
  AArch64 ones (numbers, `openat` flags, the stat layout, `clone`'s argument
  order; poll, dup2, pause and fork from their replacements).
- Under ARM64 emulation all native tests pass, also collecting at every
  allocation, with threads, processes, devices and the file sandbox, and the
  ARM64 compiler reproduces itself. CI of the public repository runs them on
  ARM64 runners; the Release workflow tests the aarch64 archive there.

## 0.9.0 — 2026-12-04

**Ink no longer needs C.** The compiler writes x86-64 executables itself (PE
for Windows, ELF for Linux) with a runtime of its own; `ink run`, `ink test` and
`ink build --exe` use it on x86-64 Windows and Linux, the release compilers are
written by it, and `./build.sh` builds the compiler from its sources with an
earlier Ink compiler as the seed — no C compiler, assembler or linker at any
step. The C back end and `bootstrap/ink.c` remain for other systems.

### Fewer tokens for models
- `ink check --brief` prints each diagnostic on one line with its message and
  hint (`E0307@8:3 cannot assign to 'b': it is immutable; hint: ...`): the
  information of `--json` in about a third of the tokens. `ink guide` now
  recommends it.
- The same error at several places is shown once with the other lines
  (`... (also on lines 45, 46, 48)`) in the text and brief forms; a misspelt
  function called 12 times went from ~600 tokens of output to ~40. `--json`
  still lists every diagnostic.
- `assert(cond)` may leave out the message (models write it from habit); a
  failure reads `panic at line N: assertion failed`.

### Native code speed
- Doubles in local variables live in xmm6–xmm11, and register allocation
  weighs uses inside loops more: nbody 128 → 99 ms.
- Values on the operand stack that a block or `if` does not change (a local it
  does not assign, a constant) are no longer written to memory around it, as
  every bounds check did: a loop summing a `[Float]` 83 → 40 ms; matmul
  133 → 120 ms, collatz 215 → 200 ms.
- Loop versioning in the native and WebAssembly back ends (the C back end had
  it): an inner `for j in a..b` loop over `xs[j]` / `xs[k + j]` runs without
  per-access checks after one test before the loop proves them all in range,
  with traps where they were. matmul 117 → 56 ms. Checked against the C back
  end by a new differential fuzzer, `tests/loopfuzz2.mjs` (random loops with
  out-of-range and overflowing indexes).
- `tests/web.mjs` runs every test program on the WebAssembly and JavaScript
  back ends with the browser host; CI runs it.

### Distribution
- First release with prebuilt archives: Linux x86_64 and aarch64 (static),
  Windows x86_64 and ARM64, with `SHA256SUMS`. Each holds the single `ink`
  executable, the reference, the guide and examples (`tools/dist.sh`).
- Ink is licensed under the MIT License.
- Continuous integration on Linux (GCC) and Windows (zig cc); tagged releases
  are built, tested and drafted by the Release workflow.
- Programs written in Ink for usability trials are no longer part of the
  language repository.
- `./build.sh` starts from an Ink compiler when `INK_SEED` names one (or `ink`
  is on the PATH and `CC` is not set) on x86-64 Windows and Linux: the seed
  compiles the sources with the native back end until the compiler reproduces
  itself, with no C compiler. Otherwise it starts from `bootstrap/ink.c` as
  before.
- `tools/dist.sh` writes the x86-64 release compilers with the compiler itself;
  only the ARM64 ones are still compiled from C (with zig).

### Library
- `chan_recv_any(cs: [Chan<T>]) -> (Int, T)?` waits for a value on any of up to
  256 channels and returns the channel's index with the value; `none` once
  every channel is closed and empty. The search starts at a rotating position,
  so a busy channel cannot starve the others.
- `chan_recv_any_for(cs, ms)`: the same with a time limit.
- `thread_wait_all(ts: [Thread])`.

### Compiler and tools
- **Native back end, first stage** (`ink build app.ink --target=native`,
  `--os=windows|linux`): the compiler writes an x86-64 executable itself — PE
  for Windows, static ELF for Linux — with no C compiler, assembler or linker.
  It translates the checked WebAssembly module into machine code
  (`compiler/xgen.ink`, `x64.ink`, `exe.ink`, `xrt.ink`) with a runtime of
  its own on top of Linux system calls and the Windows API. A hello program is
  7 KB. All 102 test programs that use no files, processes, sockets or
  threads give the same output on Windows and Linux (`tests/native.sh`, in CI).
  Files, directories, environment variables, sleeping and memory statistics
  work too: their runtime is written in Ink (`lib/native.ink`, added to the
  prelude for this target) on top of raw Linux system calls and Windows
  functions, with the same file sandbox as the C runtime (relative paths
  below the current directory, no links, junctions, hard links or device
  names, every check made on the opened file); `tests/sandbox.sh` passes
  with `NATIVE=1` on both systems. `--no-sandbox` builds a program trusted
  with the whole file system (as the compiler is).
  Memory is reclaimed by a garbage collector of the native runtime's own
  (`compiler/xgc.ink`, machine code): non-moving mark-sweep over 64 KiB pages
  with 24 size classes and page runs for large objects; roots are the machine
  stack (scanned conservatively — translated code keeps every value in frame
  slots), the globals and the runtime's variables; the heap is traced
  precisely from a type table. `--gc-stress` collects at every allocation:
  all tests pass that way too, on Windows and Linux.
  **The compiler compiles itself without C**: built with
  `--target=native --no-sandbox`, it writes the same C as the C-built
  compiler and reproduces its own executable byte for byte
  (`tests/native.sh` checks both). It is about 2.5× slower than the C-built
  compiler for now.
  Other programs run as with the C runtime (`proc_run`, `proc_exec`,
  `proc_start` / `proc_wait`, allow list, time limits that stop the whole
  process group or job, only the standard handles inherited): on Linux with
  `fork` / `execve` and unnamed temporary files, on Windows with
  `CreateProcessW`, a handle list and a job object (`NATIVE=1 tests/proc.sh`).
  TCP sockets work too (`net_connect`, `net_listen`, `net_accept`,
  `net_wait`, ...), with the C runtime's allow lists and its refusal of names
  that resolve to local addresses: through Winsock on Windows, and on Linux
  through system calls with a resolver of its own (`/etc/hosts`, then DNS
  over UDP to the servers of `/etc/resolv.conf`), since there is no C library
  (`NATIVE=1 tests/net.sh`).
  Devices (serial ports with their line settings, device files) and FFI
  work too (`NATIVE=1 tests/dev.sh`, `tests/ffi.sh`): on Windows through the
  COM API and LoadLibraryW / GetProcAddress; on Linux through termios ioctls,
  and for FFI the program is written as a dynamically linked ELF (its own
  `.dynamic`, symbols and relocations) so that the system's loader hands it
  `dlopen` and `dlsym` — the only case where a native program loads anything.
  Threads and channels work as with the C runtime: every thread has its own
  context block (in R15: scratch memory, globals, stack limits, collector
  state), heap pages and collector; values cross threads only as copies
  (`compiler/xthr.ink` copies a value's objects into a block and rebuilds them
  in the receiving heap; references to the main thread's constants are
  shared); a finished thread's pages go back at once. Threads start with
  `clone` on Linux and `CreateThread` on Windows; the runtime's lock and
  condition are a futex on Linux and an SRW lock with a condition variable on
  Windows; the tables, queues and waits are in Ink (`lib/native.ink`)
  (`NATIVE=1 tests/threads.sh`: stress test normally and collecting at every
  allocation, a panic in a thread, handles shared by threads, a thread
  waiting for itself).
  **The native back end now covers everything the C runtime does**, and
  `ink run`, `ink test` and `ink build --exe` use it on x86-64 Windows and
  Linux: they need no C compiler there any more (`INK_BACKEND=c` goes back to
  the C path). A trap still prints the call path: the translator records, for
  every call between functions of the program, its return address and source
  line, and the trap code walks the frames (no cost until a trap). Files opened
  with `file_open` are written through a 4 KiB buffer as in C (`file_flush`).
  A crash of a native program (an access violation or illegal instruction —
  always a bug of the compiler) is reported like a trap, with the offset in
  the machine code and the call path; `--map=FILE` writes where each function
  starts. Found that way: on Windows the argument block was allocated in the
  collected heap and its first word (argc) was read as an object header,
  crashing natively built programs given four or more arguments.
- `ink guide` prints the core of the guide (16.7 KB, from 22.4 KB): files,
  processes, network, devices, FFI, threads, JSON and dates moved to topics
  read only when needed (`ink guide threads`, …; `ink guide all` for
  everything), so a model spends about a quarter fewer tokens to learn Ink.
- `ink feedback` lets an AI agent (or a person) report what got in its way —
  a bug, an unclear diagnostic, a gap in the guide, a missing feature — as a
  GitHub issue labelled `ai-feedback`, with the Ink version, platform, and
  optionally the program and its diagnostics. Nothing is sent without
  `--submit`, which uses the GitHub CLI; otherwise it prints the report and a
  link to the filled-in issue form. `ink guide` tells agents about it.
- A tuple part must be a plain decimal number: `t.0x1` and `t.01` are E0100
  instead of being read as `t.1`.
- `thread_start` cannot be used as a function value (E0302); passing it around
  used to skip the effect check of the function it starts.

### Runtime
- File and background-program ids carry a generation number: a copy of a
  closed `File` or `Proc` can no longer act on a new handle that reuses the
  slot.
- Closing files, reaping background programs and closing sockets happen under
  the runtime lock, so two threads closing copies of one handle no longer free
  it twice.
- A thread that waits for itself panics instead of hanging.
- A very large limit in `chan_recv_for` means "no limit" instead of
  overflowing.
- When several threads panic at once, one message is printed whole.

### Compatibility notes
- On x86-64 Windows and Linux, `ink run`, `ink test` and `ink build --exe` make
  native code without a C compiler; `INK_BACKEND=c` gives the previous
  behaviour. Results, traps, messages and call paths are the same.
- `t.0x1`, `t.0b1` and `t.01` no longer compile.
- `let f = thread_start` no longer compiles; call `thread_start(...)` directly.

### Verification
- Sixth adversarial round (threads only): 8 defects, all fixed, each with a
  regression test (`tests/threads/handles.ink`, `tests/threads/self_wait.ink`,
  `tests/errors/threads.ink`).
- ThreadSanitizer, AddressSanitizer and UndefinedBehaviorSanitizer report
  nothing on the thread tests (Linux).
- 29th usability trial (threads, Claude Haiku, guide only): 6 of 6 tasks
  solved on the first attempt with no compiler diagnostic.

## 0.8.0 — 2026-12-03

### Language
- Threads and channels in the same process, for native programs:
  `thread_start(fn() ...) -> Thread`, `thread_wait`, `thread_done`, and
  `Chan<T>` with `chan_new`, `chan_send`, `chan_recv`, `chan_recv_for`,
  `chan_close`, `chan_len`.
- Threads share no memory. A value sent on a channel is copied into the
  receiving thread's heap (cycles stay cycles), so Ink code cannot race on a
  value and needs no locks.
- Calling `thread_start` requires the effects of the function it starts, so
  `uses` declarations cannot be bypassed through a thread.

### Runtime
- Each thread has its own heap, garbage collector and shadow stack; a
  collection in one thread never stops another, and the collector takes no
  lock.
- A finished thread returns its whole heap.
- Static objects (string literals, payload-free variants) are created marked:
  no collector writes to them, and they are shared between threads instead of
  copied.
- Process-wide tables (files, connections, listeners, devices, libraries,
  background programs) are claimed under one lock; blocking calls do not hold
  it.
- Limits: 256 threads and 4096 channels at a time.

### Compiler and tools
- `--target=wasm` and `--target=js` refuse programs that use threads (E0402).
- `-pthread` is added automatically when a program uses threads.

### Compatibility notes
- None. Programs without threads compile to the same code as before and use no
  thread-local state.

### Verification
- `tests/threads.sh`: producer/consumer stress test, also with a collection on
  every allocation (`-DINK_GC_STRESS`) and under ThreadSanitizer (`TSAN=1`);
  panics inside threads; target refusal.
- An allocation-heavy job split across 8 threads ran 5.9× faster than on one
  (1,105 ms → 188 ms, 16-core PC).

## 0.7.0 — 2026-12-03

### Language
- `match` as an expression: `let x = match v { ... }`, `x = match ...`,
  `return match ...`. Each arm ends in a value or leaves with `return`,
  `break`, `continue` or `panic`.
- Tuples of 2 to 4 parts: `(Int, Str)`, `(1, "a")`, `t.0`, `let (a, b) = f()`.
- Text blocks: multi-line strings between `"""` lines. The indentation of the
  closing `"""` is removed from every line; there are no escapes.

All three are rewritten by the parser into existing forms, so the back ends did
not change.

### Verification
- Fifth adversarial round on the new syntax: 7 defects, 6 fixed (the seventh,
  `t.0x1`, was fixed in 0.8.1).

## 0.6.2 — 2026-12-03

- First version of text blocks (completed in 0.7.0).

## 0.6.1 — 2026-12-03

### Library
- `file_flush`, `file_sync` (asked for by the 28th trial, a 1,873-line
  key-value database server written with no compiler diagnostic).

### Verification
- Whole test suite and the compiler's self-compilation under ASan and UBSan
  (Linux, GCC 12): no report.

## 0.6.0 — 2026-12-03

### Language
- Struct fields are always assignable; `let` variables stay fixed.
- `if let` / `while let`, `for k, v in m`, map literals `{"a": 1}`, `try` in
  `main`, `??` on results.
- `main` and parameterless `test_...` functions infer their effects; every
  other function still declares `uses`. A missing declaration is reported for
  the whole call chain in one check.

### Library
- Background processes: `proc_start`, `proc_wait`, `proc_wait_any`,
  `proc_running`, `proc_stop`.
- Files and directories: `rename_file`, `file_size`, `make_dir`, `remove_dir`,
  `remove_tree`, `dir_exists`, `walk_dir`, `path_join`, `file_open(p, "x")`,
  `file_seek`, `file_with`.
- Sockets: `net_lines`, `net_read_line`. Also `process_id`.
- `format`, seeded random numbers (`rng_*`, the same sequence on every back
  end), calendar dates (`Date`, `parse_date`, `date_*`), `sorted_by`,
  `insert_at`, `remove_at`, `find_last`, `words`, `reverse`, `concat`,
  `unwrap_or`, `is_digit` and others.

### Compatibility notes
- A discarded return value is an error only for results (`T!`) and for
  standard functions that change nothing.

### Verification
- Four adversarial rounds (34 confirmed defects, all fixed) and eleven
  small-model usability trials.

## 0.5.0 — 2026-12-02

### Language
Syntax that small models wrote by habit now compiles:
- `cond ? a : b`; `==` on optionals of `Int`, `Float`, `Bool`, `Str` and
  payload-free enums; `< <= > >=` on strings (byte order).
- `for i, x in xs`; `match` on strings, numbers and constants.
- `m[k]`, `m[k] = v`, `for k in m` on `Map` and `IntMap`.
- Calls whose plain return value is unused.

### Library
- `concat`, `reverse`, `sum_ints`, `sum_floats`, `find_int`, `find_str`,
  `is_digit`, `is_alpha`, `is_ok`, `is_err`, `expect_int`, `expect_str`,
  `expect_bool`, `expect_float`.

### Compatibility notes
- `??` now binds tighter than every other binary operator:
  `f(x) ?? -1 == 2` means `(f(x) ?? -1) == 2`.

## 0.4.0 — 2026-12-02

### Language
- Effects `proc` (run other programs), `dev` (serial ports and device files)
  and `ffi` (call C functions of shared libraries).
- Programs may define names that the standard library also defines; their own
  definition wins.

### Library
- Float math (`sin` … `pow`), `parse_float`, JSON (`Json`, `json_parse`,
  `json_text`), sorting, `map` / `filter` / `fold`, text and number formatting,
  integer-keyed maps, `env_get`.
- `Map` became a hash table with balanced-tree buckets (still O(log n) in the
  worst case, with no random seed).

### Compiler and tools
- `ink run`, `ink build --exe`, `ink test`, `ink guide`, `ink doc`.
- Traps inside standard functions report the program's line and call path.
- The JavaScript back end keeps Ints as numbers while they fit and switches to
  BigInt beyond 2^53 (1.2–13× the time of C, from 10–154×).

### Compatibility notes
- Allow lists became optional: `net`, `proc`, `dev` and `ffi` are unrestricted
  unless `INK_ALLOW_*` is set.

## 0.3.0 — 2026-12-01

- Effect `net`: outgoing TCP connections, listening sockets and `net_wait`,
  restricted by `INK_ALLOW_NET` / `INK_ALLOW_LISTEN`.
- `SECURITY.md`: guarantees, trust boundaries and an audit guide.
- Tests on ARM64, RISC-V 64 and big-endian s390x.
- File sandbox checks the opened file itself and refuses hard links.

## 0.2.0 — 2026-11-30

- First public form of the language: compiler, C, WebAssembly-GC and
  JavaScript back ends, tests and documentation.
- The compiler is written in Ink and compiles itself to a byte-identical fixed
  point (`bootstrap/ink.c`).
- `ink fmt`, `ink explain`, `ink spec`, `ink lsp` and a VS Code extension.
- Method-call syntax `x.f(a)`, named modules `import "x.ink" as m`.
- Loop versioning in the C back end (matrix multiply 21 ms → 3 ms).
