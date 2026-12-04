// `ink feedback`: a report from a code generator (or a person) to the maintainers of Ink,
// as a GitHub issue of the Ink repository.
//
//   ink feedback --kind=KIND --title=TEXT (--body=TEXT | --body-file=PATH)
//                [--file=PROGRAM.ink] [--agent=NAME] [--submit] [--json]
//
// Any model (or person) may write it: the reporter names itself with --agent. Without
// --submit nothing leaves the machine: the report is printed with a link that opens it,
// filled in, in the browser, and --out / --json hand it to whatever GitHub access the
// reporter has. --submit files it with the GitHub CLI (`gh issue create`) if installed.
import "driver.ink"

const FEEDBACK_REPO: Str = "O-DG/ink_lang"
const FEEDBACK_LABEL: Str = "ai-feedback"
// the longest program attached whole; a longer one is cut (issues are limited to 65536 characters)
const FEEDBACK_MAX_PROGRAM: Int = 20000

fn feedback_kinds() -> [Str] {
  return ["bug", "diagnostic", "docs", "missing", "friction", "other"]
}

fn feedback_usage() -> Str {
  return "usage: ink feedback --kind=KIND --title=TEXT (--body=TEXT | --body-file=PATH)\n"
    + "                    [--file=PROGRAM.ink] [--agent=NAME] [--out=FILE] [--submit] [--json]\n\n"
    + "Reports something about Ink to its maintainers as a GitHub issue.\n"
    + "  --kind       bug        the compiler, a back end or the runtime did something wrong\n"
    + "               diagnostic a diagnostic or its hint was wrong, unclear or led the wrong way\n"
    + "               docs       the guide, the reference or `ink doc` was missing something or wrong\n"
    + "               missing    a language feature or library function you needed does not exist\n"
    + "               friction   it works, but writing it was harder than it should be\n"
    + "               other\n"
    + "  --title      one line\n"
    + "  --body       what you tried, what happened, what you expected (or --body-file)\n"
    + "  --file       attach this program and the diagnostics `ink check` gives for it\n"
    + "  --agent      who reports: your own model or tool name, whatever it is (or INK_FEEDBACK_AGENT)\n"
    + "  --out        also write the issue body to FILE (Markdown), to file it with any GitHub tool\n"
    + "  --submit     file the issue with the GitHub CLI (gh) if it is installed; without it, nothing is sent\n"
    + "  --json       print {title, labels, body, url, submitted, issue} as JSON\n\n"
    + "Submitted reports are public. Do not include secrets or code you may not share."
}

// The value of an option written --name=value, if a is that option.
fn opt_value(a: Str, name: Str) -> Str? {
  let p = "--" + name + "="
  if starts_with(a, p) { return some(substr(a, len(p), len(a))) }
  return none
}

// Percent-encoding for a URL query value.
fn url_encode(s: Str) -> Str {
  let out: [Int] = []
  let hex = "0123456789ABCDEF"
  for i in 0..len(s) {
    let c = s[i]
    let plain = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
      || c == '-' || c == '_' || c == '.' || c == '~'
    if plain {
      push(out, c)
    } else {
      push(out, '%')
      push(out, hex[c >> 4])
      push(out, hex[c & 15])
    }
  }
  return from_bytes(out)
}

fn feedback_platform() -> Str uses env, proc {
  match env_get("OS") {
    some(v) {
      if v == "Windows_NT" {
        let arch = env_get("PROCESSOR_ARCHITECTURE") ?? "unknown"
        return "Windows " + arch
      }
    }
    none { }
  }
  match proc_run("uname", ["-sm"], "", 5000) {
    ok(r) {
      if r.status == 0 { return trim(r.out) }
    }
    err(_) { }
  }
  return "unknown"
}

// A fenced block that the text inside cannot close.
fn fenced(lang: Str, text: Str) -> Str {
  var fence = "```"
  while find(text, fence, 0) >= 0 { fence = fence + "`" }
  return fence + lang + "\n" + trim_right(text) + "\n" + fence
}

struct Feedback {
  kind: Str,
  title: Str,
  agent: Str,
  version: Str,
  what: Str,
  program: Str,
  diagnostics: Str
}

// The issue body. Its headings are the labels of the issue form
// .github/ISSUE_TEMPLATE/ai_feedback.yml, so both ways give the same shape.
fn feedback_body(f: Feedback) -> Str {
  var b = "### Kind\n\n" + f.kind + "\n\n"
  b = b + "### Reported by\n\n" + f.agent + "\n\n"
  b = b + "### Ink version and platform\n\n" + f.version + "\n\n"
  b = b + "### What happened\n\n" + f.what + "\n\n"
  if len(f.program) > 0 { b = b + "### Program\n\n" + fenced("ink", f.program) + "\n\n" }
  if len(f.diagnostics) > 0 { b = b + "### Diagnostics\n\n" + fenced("json", f.diagnostics) + "\n\n" }
  return b + "---\n_Filed with `ink feedback`._\n"
}

// A link to the issue form, filled in. GitHub fills form fields from query values
// named after the field ids; the program is left out if the link would be too long.
fn feedback_url(f: Feedback, repo: Str) -> Str {
  let base = "https://github.com/" + repo + "/issues/new?template=ai_feedback.yml"
    + "&labels=" + url_encode(FEEDBACK_LABEL)
    + "&title=" + url_encode(f.title)
    + "&kind=" + url_encode(f.kind)
    + "&agent=" + url_encode(f.agent)
    + "&version=" + url_encode(f.version)
    + "&what=" + url_encode(f.what)
  let full = base + "&program=" + url_encode(f.program) + "&diagnostics=" + url_encode(f.diagnostics)
  if len(full) <= 8000 { return full }
  return base
}

fn feedback_json(f: Feedback, body: Str, url: Str, submitted: Bool, issue: Str) -> Str {
  return "{\n  \"title\": " + json_str(f.title)
    + ",\n  \"labels\": [" + json_str(FEEDBACK_LABEL) + "]"
    + ",\n  \"body\": " + json_str(body)
    + ",\n  \"url\": " + json_str(url)
    + ",\n  \"submitted\": " + Str(submitted)
    + ",\n  \"issue\": " + json_str(issue) + "\n}"
}

fn feedback_fail(msg: Str) uses io, env {
  eprint("error: " + msg + "\n\n" + feedback_usage())
  exit(2)
}

fn feedback_error(msg: Str) uses io, env {
  eprint("error: " + msg)
  exit(2)
}

// The program text (cut if very long) and the diagnostics `ink check --json` gives for it.
fn feedback_program(path: Str) -> (Str, Str) uses io, fs, env {
  match read_file(path) {
    err(e) {
      feedback_error("cannot read '" + path + "': " + e)
      return ("", "")
    }
    ok(src) {
      var text = src
      if len(text) > FEEDBACK_MAX_PROGRAM {
        text = substr(text, 0, FEEDBACK_MAX_PROGRAM) + "\n// ... cut by ink feedback (" + Str(len(src)) + " bytes in all)"
      }
      let prog = load_program(path, src)
      let parts: [Str] = []
      for d in prog.diags { push(parts, "  " + diag_json(d, prog.files)) }
      var diags = "[]"
      if len(parts) > 0 { diags = "[\n" + join(parts, ",\n") + "\n]" }
      return (text, diags)
    }
  }
}

fn feedback_command(a: [Str], version: Str) uses io, fs, env, proc {
  var kind = ""
  var title = ""
  var what = ""
  var file = ""
  var out = ""
  var agent = env_get("INK_FEEDBACK_AGENT") ?? ""
  var submit = false
  var as_json = false
  for k in 2..len(a) {
    let x = a[k]
    if x == "--help" || x == "-h" {
      print(feedback_usage())
      exit(0)
    } else if x == "--submit" {
      submit = true
    } else if x == "--json" {
      as_json = true
    } else if let some(v) = opt_value(x, "kind") {
      kind = v
    } else if let some(v) = opt_value(x, "title") {
      title = trim(v)
    } else if let some(v) = opt_value(x, "body") {
      what = trim(v)
    } else if let some(v) = opt_value(x, "body-file") {
      match read_file(v) {
        ok(t) { what = trim(t) }
        err(e) { feedback_error("cannot read '" + v + "': " + e) }
      }
    } else if let some(v) = opt_value(x, "file") {
      file = v
    } else if let some(v) = opt_value(x, "out") {
      out = v
    } else if let some(v) = opt_value(x, "agent") {
      agent = trim(v)
    } else {
      feedback_fail("unknown option '" + x + "'")
    }
  }
  if !contains(feedback_kinds(), kind) {
    feedback_fail("--kind must be one of: " + join(feedback_kinds(), ", "))
  }
  if len(title) == 0 { feedback_fail("missing --title") }
  if len(what) == 0 { feedback_fail("missing --body or --body-file: say what you tried, what happened and what you expected") }
  if len(agent) == 0 { agent = "not given" }
  var program = ""
  var diagnostics = ""
  if len(file) > 0 {
    let (p, d) = feedback_program(file)
    program = p
    diagnostics = d
  }
  let f = Feedback(kind: kind, title: "[" + kind + "] " + title, agent: agent,
    version: "ink " + version + ", " + feedback_platform(), what: what, program: program, diagnostics: diagnostics)
  let body = feedback_body(f)
  let repo = env_get("INK_FEEDBACK_REPO") ?? FEEDBACK_REPO
  let url = feedback_url(f, repo)
  if len(out) > 0 {
    match write_file(out, body) {
      err(e) { feedback_error("cannot write '" + out + "': " + e) }
      ok(_) { }
    }
  }
  if !submit {
    if as_json {
      print(feedback_json(f, body, url, false, ""))
    } else {
      print("# " + f.title + "\n\n" + body)
      print("Nothing was sent. To file this report as an issue of " + repo + " (label " + FEEDBACK_LABEL + "), any one of:")
      print("  - open this link and press \"Create\":\n    " + url)
      print("  - file the title and body above with any GitHub tool you have (--out=FILE writes the body, --json gives all fields)")
      print("  - run the same command with --submit, if the GitHub CLI `gh` is installed and signed in")
      print("Submitted reports are public.")
    }
    exit(0)
  }
  let gh_args = ["issue", "create", "--repo", repo, "--title", f.title, "--body-file", "-"]
  var result = proc_run("gh", concat(gh_args, ["--label", FEEDBACK_LABEL]), body, 120000)
  var retry = false
  match result {
    // a repository without the label (a fork, for instance) still takes the report
    ok(r) { retry = r.status != 0 && find(r.err, "label", 0) >= 0 }
    err(_) { }
  }
  if retry { result = proc_run("gh", gh_args, body, 120000) }
  match result {
    err(e) {
      var msg = "cannot run the GitHub CLI: " + e
      if find(e, "cannot start", 0) >= 0 { msg = "the GitHub CLI (gh) is not installed or not on PATH" }
      if as_json {
        print(feedback_json(f, body, url, false, ""))
      } else {
        print("Open this link to file the report instead:\n  " + url)
      }
      eprint("error: " + msg)
      exit(2)
    }
    ok(r) {
      if r.status != 0 {
        if as_json {
          print(feedback_json(f, body, url, false, ""))
        } else {
          print("Open this link to file the report instead:\n  " + url)
        }
        eprint("error: gh issue create failed: " + trim(r.err) + "\n  hint: `gh auth login` signs in")
        exit(2)
      }
      let issue = trim(r.out)
      if as_json { print(feedback_json(f, body, url, true, issue)) } else { print("filed: " + issue) }
      exit(0)
    }
  }
}
