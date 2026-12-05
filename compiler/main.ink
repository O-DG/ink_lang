// The Ink compiler, written in Ink.
//
//   ink run <file.ink> [arguments]    compile and run
//   ink build <file.ink> [-o out.c]   compile to a self-contained C file
//   ink check <file.ink> [--json]     type-check only
//   ink version
//
// Exit status: 0 ok, 1 compile error, 2 usage or file error.
import "driver.ink"
import "cgen.ink"
import "wgen.ink"
import "jsgen.ink"
import "fmt.ink"
import "explain.ink"
import "spec_text.ink"
import "guide_text.ink"
import "lsp.ink"
import "feedback.ink"
import "xgen.ink"

const VERSION: Str = "0.11.2"

fn usage() -> Str {
  return "ink " + VERSION + " - the Ink compiler (self-hosted)\n\n"
    + "Usage:\n"
    + "  ink run <file.ink> [arguments]    compile and run in one step (unchanged programs start at once); on\n"
    + "                                    x86-64 Windows and Linux no C compiler is used (INK_BACKEND=c: through\n"
    + "                                    a C compiler: cc, gcc, clang or zig cc, or the one named by INK_CC)\n"
    + "  ink test <file.ink>... [--json|--brief]   run every `fn test_...()` of each file, each in its own process\n"
    + "                                    (--brief: only failures and the counts);\n"
    + "                                    --timeout=SECONDS per test (default 60); exit status 1 if one fails\n"
    + "  ink build <file.ink> --exe [-o app]   compile to a native executable (like ink run: no C compiler on x86-64)\n"
    + "  ink build <file.ink> [-o out.c]   compile to a self-contained C file\n"
    + "                                    then: cc -O2 -ffp-contract=off out.c -o program\n"
    + "                                    (add -lm on Unix; -lws2_32 on Windows for network programs)\n"
    + "  ink build <file.ink> --target=wasm [-o out.wasm]\n"
    + "                                    compile to a WebAssembly (GC) module (browsers, WASI hosts)\n"
    + "  ink build <file.ink> --target=native [--os=windows|linux] [-o app]\n"
    + "                                    an executable written directly as x86-64 machine code\n"
    + "                                    (no C compiler);\n"
    + "                                    --no-sandbox: trusted with the whole file system;\n"
    + "                                    --gc-stress: collect garbage at every allocation (for testing);\n"
    + "                                    --trace: a trap prints the call path\n"
    + "  ink build <file.ink> --target=js [-o out.mjs]\n"
    + "                                    compile to an ES2020 module (hosts without WebAssembly GC)\n"
    + "  ink check <file.ink> [--json]     type-check only; --json prints machine-readable diagnostics,\n"
    + "                                    --brief: one line each, CODE@LINE:COL message; hint\n"
    + "  ink fmt <file.ink>... [--check]   rewrite files in the canonical layout (indentation, blank lines);\n"
    + "                                    --check only reports files that would change (exit status 1)\n"
    + "  ink lsp                           language server for editors (diagnostics while typing; JSON-RPC on stdin/stdout)\n"
    + "  ink guide [TOPIC]                 the language on one page, written for code generators (Markdown);\n"
    + "                                    TOPIC: files proc net dev ffi threads json dates feedback, or all\n"
    + "  ink doc [NAME]                    signature and description of a built-in function (all without NAME)\n"
    + "  ink spec                          print the complete language reference (Markdown)\n"
    + "  ink explain [CODE]              what a diagnostic code means, with a wrong and a corrected example\n"
    + "  ink feedback --kind=K --title=T --body=B [--file=F] [--submit]\n"
    + "                                    report a problem or a wish to the Ink maintainers as a GitHub\n"
    + "                                    issue (nothing is sent without --submit; see ink feedback --help)\n"
    + "  ink version\n\n"
    + "Exit status: 0 ok, 1 compile error, 2 usage or file error"
}

// Replaces a trailing ".ink" with ext (or appends ext).
fn with_ext(path: Str, ext: Str) -> Str {
  var base = path
  if ends_with(path, ".ink") { base = substr(path, 0, len(path) - 4) }
  // keep only the file name: the output goes to the current directory
  var start = 0
  for i in 0..len(base) {
    if base[i] == '/' || base[i] == '\\' { start = i + 1 }
  }
  return substr(base, start, len(base)) + ext
}

// If the program could start a thread or use a channel: the first reachable user
// function that calls a thread or channel function (or the first user function).
fn thread_user(ck: Checker) -> FnInfo? {
  let reach: Map<Bool> = map_new()
  let work: [FnInfo] = []
  for f in ck.fn_order {
    if !f.prelude && (f.name == "main" || f.is_pub) {
      map_set(reach, f.name, true)
      push(work, f)
    }
  }
  var used = false
  while len(work) > 0 {
    let f = pop(work)
    for i in f.intr {
      if starts_with(i, "__thread_") || starts_with(i, "__chan_") { used = true }
    }
    for callee in f.calls {
      if !map_has(reach, callee) {
        map_set(reach, callee, true)
        push(work, unwrap(map_get(ck.fns, callee)))
      }
    }
  }
  if !used { return none }
  var first: FnInfo? = none
  for f in ck.fn_order {
    if map_has(reach, f.name) && !f.prelude {
      if is_none(first) { first = some(f) }
      for callee in f.calls {
        if starts_with(callee, "thread_") || starts_with(callee, "chan_") || starts_with(callee, "__std_thread_") || starts_with(callee, "__std_chan_") { return some(f) }
      }
    }
  }
  return first
}

// If the generated program could reach the network: the first reachable user
// function that declares `net` or uses a function that does (directly, in an
// anonymous function, or as a function value).
fn net_user(ck: Checker) -> FnInfo? {
  let reach: Map<Bool> = map_new()
  let work: [FnInfo] = []
  for f in ck.fn_order {
    if !f.prelude && (f.name == "main" || f.is_pub) {
      map_set(reach, f.name, true)
      push(work, f)
    }
  }
  while len(work) > 0 {
    let f = pop(work)
    for callee in f.calls {
      if !map_has(reach, callee) {
        map_set(reach, callee, true)
        push(work, unwrap(map_get(ck.fns, callee)))
      }
    }
  }
  var uses_net = false
  for f in ck.fn_order {
    if map_has(reach, f.name) {
      for i in f.intr {
        if starts_with(i, "__net_") { uses_net = true }
      }
    }
  }
  if !uses_net { return none }
  var first: FnInfo? = none
  var have_first = false
  for f in ck.fn_order {
    if map_has(reach, f.name) && !f.prelude {
      if !have_first {
        first = some(f)
        have_first = true
      }
      if contains(f.effects, "net") { return some(f) }
      for callee in f.calls {
        match map_get(ck.fns, callee) {
          some(g) {
            if contains(g.effects, "net") { return some(f) }
          }
          none { }
        }
      }
    }
  }
  return first
}

// One line per diagnostic, for a model fixing its program: CODE@LINE:COL message; hint: ...
// (the file is named only when it is not the one checked). A third of the tokens of --json.
fn diag_brief(d: Diag, files: [Str], file: Str) -> Str {
  var at = ""
  if d.file >= 0 && d.file < len(files) && files[d.file] != file { at = files[d.file] + ":" }
  var s = d.code + "@" + at + Str(d.line) + ":" + Str(d.col) + " " + d.msg
  if len(d.hint) > 0 { s = s + "; hint: " + d.hint }
  return s
}

// The same error at several places (a misspelt function called 12 times) is shown once, with
// the other lines: one fix removes them all, and a model reads a twelfth of the text.
// (--json keeps every diagnostic, for tools.)
fn collapse(ds: [Diag]) -> [Diag] {
  let out: [Diag] = []
  let more: [[Int]] = []
  for d in ds {
    var found = -1
    for k in 0..len(out) {
      if found < 0 && out[k].code == d.code && out[k].msg == d.msg && out[k].file == d.file { found = k }
    }
    if found < 0 {
      push(out, d)
      push(more, no_ints())
    } else {
      push(more[found], d.line)
    }
  }
  for k in 0..len(out) {
    let ls = more[k]
    if len(ls) > 0 {
      let shown: [Str] = []
      for j in 0..min(len(ls), 8) { push(shown, Str(ls[j])) }
      var tail = ""
      if len(ls) > 8 { tail = ", ..." }
      out[k].msg = out[k].msg + " (also on line" + (len(ls) > 1 ? "s " : " ") + join(shown, ", ") + tail + ")"
    }
  }
  return out
}

fn report(prog: Program, file: Str, as_json: Bool) uses io {
  if as_json {
    let parts: [Str] = []
    for d in prog.diags { push(parts, "    " + diag_json(d, prog.files)) }
    var body = "[]"
    if len(parts) > 0 { body = "[\n" + join(parts, ",\n") + "\n  ]" }
    var status = "true"
    if len(prog.diags) > 0 { status = "false" }
    print("{\n  \"ok\": " + status + ",\n  \"file\": " + json_str(file) + ",\n  \"diagnostics\": " + body + "\n}")
  } else {
    for d in collapse(prog.diags) { eprint(diag_text(d, prog.files, prog.texts) +"\n") }
    eprint(Str(len(prog.diags)) + " error(s)")
  }
}

// ---- ink run ------------------------------------------------------------------

// 64-bit FNV-1a hash of s, as 16 hexadecimal digits.
fn hash_hex(s: Str) -> Str {
  var h = -3750763034362895579
  for i in 0..len(s) { h = (h ^ s[i]) *% 1099511628211 }
  let out: [Int] = []
  for k in 0..16 {
    let d = (h >> (60 - 4 * k)) & 15
    if d < 10 { push(out, '0' + d) } else { push(out, 'a' + d - 10) }
  }
  return from_bytes(out)
}

fn words(s: Str) -> [Str] {
  let out: [Str] = []
  for w in split(s, " ") {
    if len(w) > 0 { push(out, w) }
  }
  return out
}

// The C compilers to try, each as a command with its leading arguments:
// the one named by INK_CC or CC if set, otherwise the usual names.
fn c_compilers() -> [[Str]] uses env {
  let out: [[Str]] = []
  for name in ["INK_CC", "CC"] {
    if len(out) == 0 {
      match env_get(name) {
        some(v) {
          if len(words(v)) > 0 { push(out, words(v)) }
        }
        none { }
      }
    }
  }
  if len(out) == 0 {
    push(out, ["cc"])
    push(out, ["gcc"])
    push(out, ["clang"])
    push(out, ["zig", "cc"])
  }
  return out
}

fn env_or(name: Str, fallback: Str) -> Str uses env {
  match env_get(name) {
    some(v) {
      if len(v) > 0 { return v }
    }
    none { }
  }
  return fallback
}

// A native executable for the generated C text, in the temporary directory.
// It is compiled only if the same text was not compiled before.
// With trace, a trap prints the call path (a little slower: for run and test).
fn build_exe(c_text: Str, trace: Bool) -> Str! uses fs, env, proc {
  let windows = env_or("OS", "") == "Windows_NT"
  var tmp = env_or("TMPDIR", "/tmp")
  var exe_ext = ""
  // run and test: quick to compile, with call paths; --exe: optimized
  var cc_args = ["-O2", "-ffp-contract=off"]
  if trace { cc_args = ["-O1", "-ffp-contract=off", "-DINK_TRACE"] }
  if windows {
    tmp = env_or("TEMP", env_or("TMP", "."))
    exe_ext = ".exe"
  }
  let base = tmp + "/ink-run-" + hash_hex(VERSION + join(cc_args, " ") + c_text)
  let exe = base + exe_ext
  match read_file(exe) {
    ok(_) { return ok(exe) }
    err(_) { }
  }
  match write_file(base + ".c", c_text) {
    err(e) { return err("cannot write '" + base + ".c': " + e) }
    ok(_) { }
  }
  push(cc_args, base + ".c")
  push(cc_args, "-o")
  push(cc_args, exe)
  if windows {
    if find(c_text, "#define INK_USE_NET", 0) >= 0 { push(cc_args, "-lws2_32") }
  } else {
    push(cc_args, "-lm")
    if find(c_text, "#define INK_USE_FFI", 0) >= 0 { push(cc_args, "-ldl") }
    if find(c_text, "#define INK_USE_THREAD", 0) >= 0 { push(cc_args, "-pthread") }
  }
  let tried: [Str] = []
  for cc in c_compilers() {
    let full: [Str] = []
    for k in 1..len(cc) { push(full, cc[k]) }
    for x in cc_args { push(full, x) }
    push(tried, join(cc, " "))
    match proc_run(cc[0], full, "", 600000) {
      ok(r) {
        if r.status != 0 { return err("the C compiler (" + join(cc, " ") + ") failed:\n" + r.err) }
        return ok(exe)
      }
      err(e) {
        if find(e, "cannot start", 0) < 0 { return err(e) }
      }
    }
  }
  return err("no C compiler found (tried: " + join(tried, ", ") + ")\n  hint: install one, or name it in the environment variable INK_CC (for example INK_CC=\"zig cc\")")
}

// Whether `ink run`, `ink test` and `ink build --exe` use the native back end (machine
// code written by the compiler, no C compiler): on x86-64 and ARM64 Windows and Linux,
// unless the environment variable INK_BACKEND is "c".
fn use_native() -> Bool uses env, proc {
  if env_or("INK_BACKEND", "") == "c" { return false }
  if env_or("OS", "") == "Windows_NT" { return true }
  let m = host_machine()
  return m == "x86_64" || m == "aarch64" || m == "arm64"
}

// The machine this runs on (uname -m), "" if unknown.
fn host_machine() -> Str uses env, proc {
  if env_or("OS", "") == "Windows_NT" { return env_or("PROCESSOR_ARCHITECTURE", "AMD64") }
  match proc_run("uname", ["-m"], "", 10000) {
    ok(r) { return trim(r.out) }
    err(_) { return "" }
  }
}

// Native code for this machine: AArch64 on ARM64 Windows and Linux (an x86-64 program
// emulated on ARM64 Windows sees PROCESSOR_ARCHITEW6432).
fn host_arm64() -> Bool uses env, proc {
  if env_or("OS", "") == "Windows_NT" {
    return env_or("PROCESSOR_ARCHITECTURE", "") == "ARM64" || env_or("PROCESSOR_ARCHITEW6432", "") == "ARM64"
  }
  let m = host_machine()
  return m == "aarch64" || m == "arm64"
}

fn host_os() -> Int uses env { return env_or("OS", "") == "Windows_NT" ? OS_WINDOWS : OS_LINUX }

// A native executable of the program (loaded with load_program_native) in the temporary
// directory, kept and reused while the program is unchanged. With trace, a trap prints
// the call path.
fn native_exe(prog: Program, trace: Bool) -> Str! uses fs, env, proc {
  let user_files: [Str] = []
  for k in 1..len(prog.files) { push(user_files, prog.files[k]) }
  var wasm: [Int] = []
  match generate_wasm_native(unwrap(prog.checker), user_files) {
    ok(b) { wasm = b }
    err(fname) { return err("function '" + fname + "' is too large (more than 50000 local variables)") }
  }
  let os = host_os()
  let image = from_bytes(generate_native_with(wasm, os, user_files, (trace ? 8 : 0) | (host_arm64() ? 32 : 0)))
  var tmp = env_or("TMPDIR", "/tmp")
  var ext = ""
  if os == OS_WINDOWS {
    tmp = env_or("TEMP", env_or("TMP", "."))
    ext = ".exe"
  }
  let exe = tmp + "/ink-run-" + hash_hex(VERSION + "native" + image) + ext
  match read_file(exe) {
    ok(_) { return ok(exe) }
    err(_) { }
  }
  match write_file(exe, image) {
    err(e) { return err("cannot write '" + exe + "': " + e) }
    ok(_) { }
  }
  if os != OS_WINDOWS {
    match proc_run("chmod", ["+x", exe], "", 10000) {
      ok(_) { }
      err(_) { }
    }
  }
  return ok(exe)
}

// `ink run file.ink [arguments]`: compiles the program to a native executable in
// the temporary directory (kept there and reused while the program is unchanged)
// and runs it with the given arguments. Never returns.
fn run_command(a: [Str]) uses io, fs, env, proc {
  if len(a) < 3 {
    eprint("error: missing input file\n")
    eprint(usage())
    exit(2)
  }
  let file = a[2]
  let rest: [Str] = []
  for k in 3..len(a) { push(rest, a[k]) }
  var c_text = ""
  match read_file(file) {
    err(e) {
      eprint("error: cannot read '" + file + "': " + e)
      exit(2)
    }
    ok(src) {
      if use_native() {
        let nprog = load_program_native(file, src)
        if len(nprog.diags) > 0 {
          report(nprog, file, false)
          exit(1)
        }
        match native_exe(nprog, true) {
          err(e) {
            eprint("error: " + e)
            exit(2)
          }
          ok(exe) {
            match proc_exec(exe, rest, 3600000) {
              ok(status) { exit(min(status, 255)) }
              err(e) {
                eprint("error: " + e)
                exit(2)
              }
            }
          }
        }
      }
      let prog = load_program(file, src)
      if len(prog.diags) > 0 {
        report(prog, file, false)
        exit(1)
      }
      let user_files: [Str] = []
      for k in 1..len(prog.files) { push(user_files, prog.files[k]) }
      c_text = generate_c(unwrap(prog.checker), user_files)
    }
  }
  match build_exe(c_text, true) {
    err(e) {
      eprint("error: " + e)
      exit(2)
    }
    ok(exe) {
      match proc_exec(exe, rest, 3600000) {
        ok(status) { exit(min(status, 255)) }
        err(e) {
          eprint("error: " + e)
          exit(2)
        }
      }
    }
  }
}

// ---- ink test -----------------------------------------------------------------

fn first_line(s: Str) -> Str {
  let t = trim(s)
  let at = find(t, "\n", 0)
  if at < 0 { return t }
  return trim(substr(t, 0, at))
}

// `ink test file.ink [--json] [--timeout=SECONDS]`: runs every function of the
// file named test_... (no parameters), each in its own process. A test fails if
// it traps, panics, returns an error or runs out of time. The file's own `main`,
// if it has one, is not run. Never returns.
fn test_command(a: [Str]) uses io, fs, env, proc {
  let files: [Str] = []
  var as_json = false
  var brief = false
  var seconds = 60
  for k in 2..len(a) {
    if a[k] == "--json" {
      as_json = true
    } else if a[k] == "--brief" {
      // only what failed, and one line of counts: a model reads no line per passing test
      brief = true
    } else if starts_with(a[k], "--timeout=") {
      seconds = parse_int(substr(a[k], 10, len(a[k]))) ?? 0
      if seconds < 1 || seconds > 3600 {
        eprint("error: --timeout needs a number of seconds from 1 to 3600")
        exit(2)
      }
    } else if starts_with(a[k], "-") {
      eprint("error: unknown option '" + a[k] + "'")
      exit(2)
    } else {
      push(files, a[k])
    }
  }
  if len(files) == 0 {
    eprint("error: missing input file\n")
    eprint(usage())
    exit(2)
  }
  // several files: each is tested on its own, then the totals
  let many = len(files) > 1
  var passed = 0
  var failed = 0
  var broken = 0 // files that could not be tested
  var worst = 0  // their highest exit status (1 compile error, 2 file or usage error)
  if many && as_json { print("[") }
  for k in 0..len(files) {
    if many && !as_json { print("== " + files[k]) }
    let counts = test_file(files[k], as_json, seconds, brief)
    passed += counts[0]
    failed += counts[1]
    if counts[2] > 0 { broken += 1 }
    if counts[2] > worst { worst = counts[2] }
    if many && as_json && k + 1 < len(files) { print(",") }
    if many && !as_json { print("") }
  }
  if many && as_json { print("]") }
  if many && !as_json {
    var not_run = ""
    if broken > 0 { not_run = " (" + Str(broken) + " could not be tested)" }
    print("total: " + Str(passed) + " passed, " + Str(failed) + " failed in " + Str(len(files)) + " files" + not_run)
  }
  if failed > 0 { exit(1) }
  exit(worst)
}

// Runs the tests of one file and prints their results; returns [passed, failed,
// exit status] (status 1 or 2 if the file cannot be read, compiled or has no tests).
// A file that could not be tested: says why (as JSON when asked) and gives the
// counts for the caller, [passed, failed, exit status].
fn test_broken(file: Str, as_json: Bool, status: Int, msg: Str, hint: Str) -> [Int] uses io {
  if as_json {
    print("{\n  \"ok\": false,\n  \"file\": " + json_str(file) + ",\n  \"error\": " + json_str(msg) + "\n}")
  } else {
    eprint("error: " + msg)
    if len(hint) > 0 { eprint("  hint: " + hint) }
  }
  return [0, 0, status]
}

fn test_file(file: Str, as_json: Bool, seconds: Int, brief: Bool) -> [Int] uses io, fs, env, proc {
  var src = ""
  match read_file(file) {
    err(e) {
      return test_broken(file, as_json, 2, "cannot read '" + file + "': " + e, "")
    }
    ok(text) { src = text }
  }
  let plain = load_program(file, src)
  if len(plain.diags) > 0 {
    report(plain, file, as_json)
    return [0, 0, 1]
  }
  // a `main` that runs the test named by the first argument
  let names: [Str] = []
  var body = ""
  for f in unwrap(plain.checker).fn_order {
    if !f.prelude && !f.is_lambda && f.decl.pos.file == 1 && f.name == f.decl.name && starts_with(f.name, "test_") && len(f.decl.params) == 0 && len(f.decl.tparams) == 0 {
      push(names, f.name)
      var call = f.name + "()"
      if tk(f.ret) == K_RES {
        call = "match " + f.name + "() {\n      ok(_) { }\n      err(ink_test_error) {\n        eprint(\"the test returned an error: \" + ink_test_error)\n        exit(1)\n      }\n    }"
      } else if tk(f.ret) != K_UNIT {
        call = "let _ = " + f.name + "()"
      }
      body = body + "  if ink_test_args[1] == \"" + f.name + "\" {\n    " + call + "\n    return\n  }\n"
    }
  }
  if len(names) == 0 {
    return test_broken(file, as_json, 2, "no tests in '" + file + "'",
      "a test is a function without parameters whose name starts with test_, for example `fn test_add() { assert(1 + 1 == 2, \"add\") }`")
  }
  // the file's own `main` (if any) steps aside for the one that runs the tests
  var tested = src
  // Started with anything but the name of a test, the test program behaves as the
  // program itself: a test can start its own executable again in another role
  // (proc_start(args()[0], ["server"], "")) and gets the file's own main.
  var own_main = ""
  match map_get(unwrap(plain.checker).fns, "main") {
    some(m) {
      if !m.prelude && m.decl.pos.file == 1 {
        let lines = split(src, "\n")
        let row = m.decl.pos.line - 1
        let at = find(lines[row], "main", 0)
        if at >= 0 {
          lines[row] = substr(lines[row], 0, at) + "ink_program_main" + substr(lines[row], at + 4, len(lines[row]))
          tested = join(lines, "\n")
          own_main = "  ink_program_main()\n"
        }
      }
    }
    none { }
  }
  let harness = tested + "\nfn main() uses io, fs, time, env, rand, net, proc, dev, ffi {\n  let ink_test_args = args()\n  if len(ink_test_args) < 2 { exit(2) }\n" + body + own_main + "}\n"
  let native = use_native()
  var prog = load_program(file, harness)
  if native { prog = load_program_native(file, harness) }
  if len(prog.diags) > 0 {
    report(prog, file, as_json)
    return [0, 0, 1]
  }
  let user_files: [Str] = []
  for k in 1..len(prog.files) { push(user_files, prog.files[k]) }
  var exe = ""
  var built: Str! = err("")
  if native { built = native_exe(prog, true) } else { built = build_exe(generate_c(unwrap(prog.checker), user_files), true) }
  match built {
    err(e) {
      return test_broken(file, as_json, 2, e, "")
    }
    ok(path) { exe = path }
  }
  var failed = 0
  let rows: [Str] = []
  for name in names {
    var good = false
    var status = -1
    var out = ""
    var problem = ""
    let path: [Str] = []
    match proc_run(exe, [name], "", seconds * 1000) {
      ok(r) {
        good = r.status == 0
        status = r.status
        out = r.out
        if !good {
          problem = first_line(r.err)
          // "file: runtime error: ..." -> "runtime error: ..."
          let at = find(problem, "runtime error: ", 0)
          if at > 0 { problem = substr(problem, at, len(problem)) }
          if len(problem) == 0 { problem = "exit status " + Str(r.status) }
          for line in split(r.err, "\n") {
            if starts_with(line, "  called from ") { push(path, trim(line)) }
          }
          // the outermost call is the one ink test added
          if len(path) > 0 { let _ = pop(path) }
        }
      }
      err(e) {
        problem = e
        if find(e, "timed out", 0) >= 0 { problem = "timed out after " + Str(seconds) + " s" }
      }
    }
    if !good { failed += 1 }
    if as_json {
      var ok_text = "false"
      if good { ok_text = "true" }
      push(rows, "    { \"name\": " + json_str(name) + ", \"ok\": " + ok_text + ", \"status\": " + Str(status) + ", \"error\": " + json_str(problem) + ", \"path\": " + json_str(join(path, "; ")) + ", \"output\": " + json_str(out) + " }")
    } else if good {
      if !brief { print("ok    " + name) }
    } else {
      print("FAIL  " + name + ": " + problem)
      for line in path { print("      " + line) }
      if len(trim(out)) > 0 { print("      output: " + join(split(trim(out), "\n"), "\n              ")) }
    }
  }
  let passed = len(names) - failed
  if as_json {
    var all = "true"
    if failed > 0 { all = "false" }
    print("{\n  \"ok\": " + all + ",\n  \"file\": " + json_str(file) + ",\n  \"passed\": " + Str(passed) + ",\n  \"failed\": " + Str(failed) + ",\n  \"tests\": [\n" + join(rows, ",\n") + "\n  ]\n}")
  } else if brief {
    print(file + ": " + Str(passed) + " passed, " + Str(failed) + " failed")
  } else {
    print("\n" + Str(passed) + " passed, " + Str(failed) + " failed")
  }
  return [passed, failed, 0]
}

// ---- ink doc ------------------------------------------------------------------

// The cells of a Markdown table row ("| a | b |"); `\|` is a literal bar.
fn row_cells(line: Str) -> [Str] {
  let cells: [Str] = []
  let cur: [Int] = []
  var i = 1
  while i < len(line) {
    if line[i] == '\\' && i + 1 < len(line) && line[i + 1] == '|' {
      push(cur, '|')
      i += 2
    } else if line[i] == '|' {
      push(cells, trim(from_bytes(cur)))
      while len(cur) > 0 { let _ = pop(cur) }
      i += 1
    } else {
      push(cur, line[i])
      i += 1
    }
  }
  return cells
}

fn without_ticks(s: Str) -> Str { return join(split(s, "`"), "") }

// `ink doc [NAME]`: the built-in functions (from the tables of the reference)
// whose signature mentions NAME; without NAME, all of them. Never returns.
fn doc_command(a: [Str]) uses io, env {
  var want = ""
  if len(a) > 2 { want = a[2] }
  var found = 0
  var in_builtins = false
  for line in split(spec_text(), "\n") {
    if starts_with(line, "## ") { in_builtins = starts_with(line, "## 10.") }
    if in_builtins && starts_with(line, "| `") {
      let cells = row_cells(line)
      if len(cells) >= 2 {
        let sig = without_ticks(cells[0])
        var hit = len(want) == 0
        if !hit {
          // the name must be followed by "(" or end a word: `min` finds min(a, b) but not fmin
          var at = find(sig, want, 0)
          while at >= 0 && !hit {
            let before_ok = at == 0 || !is_word_byte(sig[at - 1])
            let after = at + len(want)
            let after_ok = after == len(sig) || !is_word_byte(sig[after])
            if before_ok && after_ok { hit = true }
            at = find(sig, want, at + 1)
          }
        }
        if hit {
          found += 1
          if len(want) == 0 {
            print(sig)
          } else {
            print(sig + "\n    " + without_ticks(cells[1]))
          }
        }
      }
    }
  }
  if found == 0 {
    eprint("error: no built-in function named '" + want + "'; run `ink doc` for the list")
    exit(2)
  }
  exit(0)
}

// `ink guide`: the core of the one-page guide; `ink guide TOPIC`: one of its
// "## Topic: name — ..." sections, read only when needed; `ink guide all`: everything.
fn guide_command(a: [Str]) uses io, env {
  let text = guide_text()
  let mark = "\n## Topic: "
  let parts = split(text, mark)
  if len(a) < 3 {
    write(parts[0])
    exit(0)
  }
  if a[2] == "all" {
    write(text)
    exit(0)
  }
  let names: [Str] = []
  for k in 1..len(parts) {
    let name = substr(parts[k], 0, max(find(parts[k], " ", 0), 0))
    push(names, name)
    if name == a[2] {
      write("## Topic: " + parts[k])
      exit(0)
    }
  }
  eprint("error: no guide topic '" + a[2] + "'; topics: " + join(names, ", ") + ", all")
  exit(2)
}

fn is_word_byte(c: Int) -> Bool { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' }

fn main() uses io, fs, env, proc {
  let a = args()
  if len(a) < 2 || a[1] == "help" || a[1] == "--help" || a[1] == "-h" {
    print(usage())
    exit(0)
  }
  let cmd = a[1]
  if cmd == "version" || cmd == "--version" || cmd == "-v" {
    print(VERSION)
    exit(0)
  }
  if cmd == "lsp" {
    lsp_serve(VERSION)
    exit(0)
  }
  if cmd == "spec" {
    write(spec_text())
    exit(0)
  }
  if cmd == "explain" {
    if len(a) < 3 {
      print("Diagnostic codes (ink explain CODE):\n")
      for line in help_codes() { print("  " + line) }
      exit(0)
    }
    match explain(a[2]) {
      some(text) {
        print(text)
        exit(0)
      }
      none {
        eprint("error: unknown diagnostic code '" + a[2] + "'; run `ink explain` for the list")
        exit(2)
      }
    }
  }
  if cmd == "fmt" {
    var check_only = false
    let paths: [Str] = []
    for k in 2..len(a) {
      if a[k] == "--check" {
        check_only = true
      } else if starts_with(a[k], "-") {
        eprint("error: unknown option '" + a[k] + "'")
        exit(2)
      } else {
        push(paths, a[k])
      }
    }
    if len(paths) == 0 {
      eprint("error: missing input file")
      exit(2)
    }
    var changed = 0
    var failed = false
    for path in paths {
      match read_file(path) {
        err(e) {
          eprint("error: cannot read '" + path + "': " + e)
          exit(2)
        }
        ok(text) {
          match format_source(text) {
            err(e) {
              eprint("error: cannot format '" + path + "': it has a lexical error (" + e + "); see `ink check`")
              failed = true
            }
            ok(formatted) {
              if formatted != text {
                changed += 1
                if check_only {
                  print("would reformat " + path)
                } else {
                  match write_file(path, formatted) {
                    err(e) {
                      eprint("error: cannot write '" + path + "': " + e)
                      exit(2)
                    }
                    ok(_) { print("formatted " + path) }
                  }
                }
              }
            }
          }
        }
      }
    }
    if failed || (check_only && changed > 0) { exit(1) }
    exit(0)
  }
  if cmd == "run" { run_command(a) }
  if cmd == "test" { test_command(a) }
  if cmd == "doc" { doc_command(a) }
  if cmd == "feedback" { feedback_command(a, VERSION) }
  if cmd == "guide" { guide_command(a) }
  if cmd != "build" && cmd != "check" {
    eprint("error: unknown command '" + cmd + "'\n")
    eprint(usage())
    exit(2)
  }
  var file = ""
  var out_file = ""
  var as_json = false
  var brief = false
  var want_exe = false
  var target = "c"
  var native_os = ""
  var native_arm64 = false
  var native_arch_given = false
  var no_sandbox = false
  var gc_stress = false
  var trace_calls = false
  var map_file = ""
  var i = 2
  while i < len(a) {
    if a[i] == "-o" && i + 1 < len(a) {
      out_file = a[i + 1]
      i += 2
    } else if a[i] == "--json" {
      as_json = true
      i += 1
    } else if a[i] == "--exe" {
      want_exe = true
      i += 1
    } else if a[i] == "--brief" {
      brief = true
      i += 1
    } else if a[i] == "--target=wasm" || a[i] == "--target=c" || a[i] == "--target=js" || a[i] == "--target=native" {
      target = substr(a[i], 9, len(a[i]))
      i += 1
    } else if starts_with(a[i], "--map=") {
      // native programs: also write where each function's machine code starts (for crashes)
      map_file = substr(a[i], 6, len(a[i]))
      i += 1
    } else if a[i] == "--trace" {
      // native programs: a trap prints the call path (as ink run and ink test build them)
      trace_calls = true
      i += 1
    } else if a[i] == "--gc-stress" {
      // native programs: collect garbage at every allocation (to test the collector)
      gc_stress = true
      i += 1
    } else if a[i] == "--no-sandbox" {
      // native programs trusted with the whole file system (such as the compiler itself)
      no_sandbox = true
      i += 1
    } else if a[i] == "--arch=arm64" || a[i] == "--arch=x86_64" {
      native_arm64 = a[i] == "--arch=arm64"
      native_arch_given = true
      i += 1
    } else if a[i] == "--os=windows" || a[i] == "--os=linux" {
      native_os = substr(a[i], 5, len(a[i]))
      i += 1
    } else if starts_with(a[i], "-") {
      eprint("error: unknown option '" + a[i] + "'")
      exit(2)
    } else {
      file = a[i]
      i += 1
    }
  }
  if len(file) == 0 {
    eprint("error: missing input file\n")
    eprint(usage())
    exit(2)
  }
  if want_exe && target == "c" && use_native() {
    // an executable without a C compiler
    target = "native"
    want_exe = false
  }
  if trace_calls && target != "native" {
    eprint("error: --trace is for --target=native")
    exit(2)
  }
  match read_file(file) {
    err(e) {
      if as_json {
        print("{\n  \"ok\": false,\n  \"file\": " + json_str(file) + ",\n  \"error\": " + json_str("cannot read '" + file + "': " + e) + ",\n  \"diagnostics\": []\n}")
      } else {
        eprint("error: cannot read '" + file + "': " + e)
      }
      exit(2)
    }
    ok(src) {
      var prog = load_program(file, src)
      if target == "native" { prog = load_program_native(file, src) }
      if len(prog.diags) > 0 {
        if brief && cmd == "check" {
          for d in collapse(prog.diags) { print(diag_brief(d, prog.files, file)) }
        } else {
          report(prog, file, as_json)
        }
        exit(1)
      }
      if cmd == "check" {
        if as_json { report(prog, file, true) } else { print("ok: " + file) }
        exit(0)
      }
      if target != "c" {
        // threads exist only in native programs (C or native back end)
        var thr_fn = thread_user(unwrap(prog.checker))
        if target == "native" { thr_fn = none }
        match thr_fn {
          some(f) {
            push(prog.diags, Diag(code: "E0402", msg: "threads and channels are only available in native programs (C back end), not for --target=" + target,
              file: f.decl.pos.file, line: f.decl.pos.line, col: f.decl.pos.col, hint: "build without --target"))
            report(prog, file, as_json)
            exit(1)
          }
          none { }
        }
        // sockets exist only in native programs (C or native back end)
        var net_fn = net_user(unwrap(prog.checker))
        if target == "native" { net_fn = none }
        match net_fn {
          some(f) {
            push(prog.diags, Diag(code: "E0402", msg: "the 'net' effect is only available in native programs (C back end), not for --target=" + target,
              file: f.decl.pos.file, line: f.decl.pos.line, col: f.decl.pos.col, hint: "build without --target, or keep the network code out of this program"))
            report(prog, file, as_json)
            exit(1)
          }
          none { }
        }
      }
      let user_files: [Str] = []
      for k in 1..len(prog.files) { push(user_files, prog.files[k]) }
      var c_text = ""
      if target == "native" {
        // machine code for this or the given operating system, from the WebAssembly module
        match generate_wasm_native(unwrap(prog.checker), user_files) {
          ok(bytes) {
            var os = OS_LINUX
            if native_os == "windows" || (native_os == "" && env_or("OS", "") == "Windows_NT") { os = OS_WINDOWS }
            // without --arch: this machine's, when the system is this machine's too
            if !native_arch_given && (native_os == "" || (native_os == "windows") == (host_os() == OS_WINDOWS)) {
              native_arm64 = host_arm64()
            }
            let nopts = (no_sandbox ? 1 : 0) | (gc_stress ? 4 : 0) | (trace_calls ? 8 : 0) | (native_arm64 ? 32 : 0)
            c_text = from_bytes(generate_native_with(bytes, os, user_files, nopts))
            if len(map_file) > 0 {
              let _ = write_file(map_file, from_bytes(generate_native_with(bytes, os, user_files, nopts | 16)))
            }
            if len(out_file) == 0 {
              if os == OS_WINDOWS { out_file = with_ext(file, ".exe") } else { out_file = with_ext(file, "") }
            }
          }
          err(fname) {
            push(prog.diags, Diag(code: "E0101", msg: "function '" + fname + "' is too large (more than 50000 local variables)",
              file: 1, line: 1, col: 1, hint: "split the function into smaller functions"))
            report(prog, file, as_json)
            exit(1)
          }
        }
      } else if target == "wasm" {
        match generate_wasm(unwrap(prog.checker), user_files) {
          ok(bytes) { c_text = from_bytes(bytes) }
          err(fname) {
            push(prog.diags, Diag(code: "E0101", msg: "function '" + fname + "' is too large for WebAssembly (more than 50000 local variables)",
              file: 1, line: 1, col: 1, hint: "split the function into smaller functions"))
            report(prog, file, as_json)
            exit(1)
          }
        }
        if len(out_file) == 0 { out_file = with_ext(file, ".wasm") }
      } else if target == "js" {
        c_text = generate_js(unwrap(prog.checker), user_files)
        if len(out_file) == 0 { out_file = with_ext(file, ".mjs") }
      } else {
        c_text = generate_c(unwrap(prog.checker), user_files)
        if want_exe {
          // a native executable: compiled like `ink run` does, then copied to its place
          var exe_ext = ""
          if env_or("OS", "") == "Windows_NT" { exe_ext = ".exe" }
          if len(out_file) == 0 { out_file = with_ext(file, exe_ext) }
          match build_exe(c_text, false) {
            err(e) {
              eprint("error: " + e)
              exit(2)
            }
            ok(built) {
              match read_file(built) {
                ok(image) { c_text = image }
                err(e) {
                  eprint("error: " + e)
                  exit(2)
                }
              }
            }
          }
        } else if len(out_file) == 0 {
          out_file = with_ext(file, ".c")
        }
      }
      match write_file(out_file, c_text) {
        err(e) {
          eprint("error: cannot write '" + out_file + "': " + e)
          exit(2)
        }
        ok(_) {
          if (want_exe || target == "native") && !(native_os == "windows" || (native_os == "" && env_or("OS", "") == "Windows_NT")) {
            // write_file makes an ordinary file: mark it as a program
            match proc_run("chmod", ["+x", out_file], "", 10000) {
              ok(_) { }
              err(_) { }
            }
          }
          print("wrote " + out_file + " (" + Str(len(c_text)) + " bytes)")
        }
      }
    }
  }
}
