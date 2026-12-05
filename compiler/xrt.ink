// The runtime of the native back end, written as machine code with the
// assembler: the entry point, memory allocation, trap messages, and the host
// functions of the WebAssembly module (WASI) on top of Linux system calls or the
// Windows API.
//
// Internal routines take their arguments in RDI, RSI, RDX, RCX, R8 and may change
// every register except RBP, RSP, RBX and R12-R15. Host functions are called like
// translated functions: arguments at [rbp + 16 + 8 * i], result in RAX.

// trap kinds of machine-level checks
const XT_UNREACHABLE: Int = 0   // an Ink trap: the kind and line are in globals 0 and 1
const XT_NULL: Int = 1
const XT_BOUNDS: Int = 2
const XT_MEMORY: Int = 3
const XT_DIVZERO: Int = 4
const XT_OVERFLOW: Int = 5
const XT_CONVERT: Int = 6
const XT_CAST: Int = 7
const XT_STACK: Int = 8
const XT_OOM: Int = 9
const XT_COUNT: Int = 10

// a large region for the heap: reserved at start, used as needed
const HEAP_RESERVE: Int = 68719476736       // 64 GiB of address space
const WIN_COMMIT_STEP: Int = 4194304        // Windows: commit 4 MiB at a time

// The Windows functions lib/native.ink calls with __win(number, ...): the number is the
// position in this list. lib/native.ink names the same numbers (const __W_...).
fn win_api_names() -> [Str] {
  return ["CreateFileW", "CloseHandle", "ReadFile", "WriteFile", "GetFileType", "GetFileInformationByHandle",
    "GetFinalPathNameByHandleW", "GetFileAttributesW", "SetEndOfFile", "SetFilePointerEx", "SetFileInformationByHandle",
    "MultiByteToWideChar", "WideCharToMultiByte", "CreateDirectoryW", "RemoveDirectoryW", "FindFirstFileW",
    "FindNextFileW", "FindClose", "GetLastError", "DeleteFileW", "MoveFileExW", "GetFullPathNameW", "FlushFileBuffers",
    "GetEnvironmentVariableW", "SetLastError", "Sleep", "GetCurrentProcessId", "GetFileSizeEx",
    "GetTempPathW", "GetTempFileNameW", "CreateProcessW", "WaitForSingleObject", "TerminateProcess",
    "GetExitCodeProcess", "CreateJobObjectW", "AssignProcessToJobObject", "TerminateJobObject", "ResumeThread",
    "InitializeProcThreadAttributeList", "UpdateProcThreadAttribute", "DeleteProcThreadAttributeList",
    "SetHandleInformation", "GetStdHandle",
    "ws2_32.dll:WSAStartup", "ws2_32.dll:socket", "ws2_32.dll:connect", "ws2_32.dll:send", "ws2_32.dll:recv",
    "ws2_32.dll:closesocket", "ws2_32.dll:ioctlsocket", "ws2_32.dll:select", "ws2_32.dll:setsockopt",
    "ws2_32.dll:bind", "ws2_32.dll:listen", "ws2_32.dll:accept", "ws2_32.dll:getsockname", "ws2_32.dll:getpeername",
    "ws2_32.dll:WSAPoll", "ws2_32.dll:getaddrinfo", "ws2_32.dll:freeaddrinfo", "ws2_32.dll:WSAGetLastError",
    "GetTickCount64", "GetCommState", "SetCommState", "SetCommTimeouts", "PeekNamedPipe", "LoadLibraryW",
    "GetProcAddress", "GetProcessHeap", "HeapAlloc", "HeapFree", "VirtualAlloc", "VirtualFree"]
}

// the name of an entry of win_api_names without its DLL ("ws2_32.dll:socket" -> "socket")
fn win_api_bare(n: Str) -> Str {
  let c = find(n, ":", 0)
  return c < 0 ? n : substr(n, c + 1, len(n))
}

// Windows imports. Sockets (ws2_32.dll) only for a program that uses them.
fn native_imports(os: Int, sockets: Bool) -> [ImportLib] {
  let libs: [ImportLib] = []
  if os != 1 { return libs }
  let k32 = ["GetStdHandle", "ExitProcess", "VirtualAlloc", "GetCommandLineW", "GetSystemTimePreciseAsFileTime",
    "QueryPerformanceCounter", "QueryPerformanceFrequency", "AddVectoredExceptionHandler", "AcquireSRWLockExclusive", "ReleaseSRWLockExclusive",
    "SleepConditionVariableSRW", "WakeAllConditionVariable", "CreateThread", "ExitThread"]
  let ws2: [Str] = []
  for n in win_api_names() {
    if starts_with(n, "ws2_32.dll:") {
      push(ws2, win_api_bare(n))
    } else if !contains(k32, n) {
      push(k32, n)
    }
  }
  push(libs, ImportLib(dll: "kernel32.dll", funcs: k32))
  if sockets { push(libs, ImportLib(dll: "ws2_32.dll", funcs: ws2)) }
  push(libs, ImportLib(dll: "shell32.dll", funcs: ["CommandLineToArgvW"]))
  push(libs, ImportLib(dll: "advapi32.dll", funcs: ["SystemFunction036"]))
  return libs
}

// runtime state in the zeroed data
struct RtVars { heap_ptr: Int, heap_commit: Int, heap_end: Int, argv: Int, heap_base: Int, buf: Int, buf_size: Int }

fn rt_vars(x: XGen) -> RtVars {
  let v = map_get(x.import_slots, "#vars")
  match v {
    some(base) {
      return RtVars(heap_ptr: base, heap_commit: base + 8, heap_end: base + 16, argv: base + 24, heap_base: base + 32,
        buf: base + 64, buf_size: 8192)
    }
    none { }
  }
  let base = bss_alloc(x, 64 + 8192)
  map_set(x.import_slots, "#vars", base)
  return rt_vars(x)
}

// ---- Windows calls ----------------------------------------------------------------

// Calls a Windows function with up to four arguments already in RCX, RDX, R8, R9:
// aligns the stack and reserves the shadow space (and room for two more arguments).
fn win_call(x: XGen, name: Str) {
  let a = x.a
  if a.arch == ARCH_A64 {
    a64_win_call(x, name, 6, false)
    return
  }
  push_r(a, RBP)
  mov_rr(a, RBP, RSP)
  alu_ri(a, ALU_AND, RSP, -16)
  sub_ri(a, RSP, 64)
  x_call_import(x, name)
  mov_rr(a, RSP, RBP)
  pop_r(a, RBP)
}

// Like win_call, with a fifth argument from R10 and a sixth from R11.
fn win_call6(x: XGen, name: Str) {
  let a = x.a
  if a.arch == ARCH_A64 {
    a64_win_call(x, name, 6, false)
    return
  }
  push_r(a, RBP)
  mov_rr(a, RBP, RSP)
  alu_ri(a, ALU_AND, RSP, -16)
  sub_ri(a, RSP, 64)
  store(a, RSP, 32, R10)
  store(a, RSP, 40, R11)
  x_call_import(x, name)
  mov_rr(a, RSP, RBP)
  pop_r(a, RBP)
}

// ---- operating system primitives ---------------------------------------------------

struct OsRoutines { write: Int, read: Int, exit: Int }

fn os_labels(x: XGen) -> OsRoutines {
  match map_get(x.import_slots, "#os") {
    some(l) { return OsRoutines(write: l, read: l + 1, exit: l + 2) }
    none { }
  }
  let w = new_label(x.a)
  let _ = new_label(x.a)
  let _ = new_label(x.a)
  map_set(x.import_slots, "#os", w)
  return OsRoutines(write: w, read: w + 1, exit: w + 2)
}

// write(RDI = fd, RSI = pointer, RDX = length) -> RAX = bytes written, or < 0
// read(RDI = fd, RSI = pointer, RDX = length) -> RAX = bytes read (0 at the end), or < 0
// exit(RDI = status)
fn rt_os(x: XGen) {
  let a = x.a
  let os = os_labels(x)
  if x.os == OS_LINUX {
    place(a, os.write)
    mov_ri(a, RAX, 1)
    syscall_op(a)
    ret(a)
    place(a, os.read)
    mov_ri(a, RAX, 0)
    syscall_op(a)
    ret(a)
    place(a, os.exit)
    mov_ri(a, RAX, 231)
    syscall_op(a)
    ud2(a)
    return
  }
  // Windows: the standard handles for fds 0, 1, 2
  for k in 0..2 {
    if k == 0 { place(a, os.write) } else { place(a, os.read) }
    push_r(a, RBX)
    push_r(a, R12)
    push_r(a, R13)
    mov_rr(a, R12, RSI)
    mov_rr(a, R13, RDX)
    // GetStdHandle(-10 - fd)
    mov_ri(a, RCX, -10)
    alu_rr(a, ALU_SUB, RCX, RDI)
    win_call(x, "GetStdHandle")
    mov_rr(a, RCX, RAX)
    mov_rr(a, RDX, R12)
    mov_rr(a, R8, R13)
    // the count goes into the slot pushed below
    push_r(a, RAX)
    mov_ri(a, RAX, 0)
    store(a, RSP, 0, RAX)
    mov_rr(a, R9, RSP)
    mov_ri(a, R10, 0)
    mov_ri(a, R11, 0)
    if k == 0 { win_call6(x, "WriteFile") } else { win_call6(x, "ReadFile") }
    pop_r(a, RCX)
    let ok_l = new_label(a)
    test_rr32(a, RAX, RAX)
    jcc(a, CC_NE, ok_l)
    mov_ri(a, RCX, -1)
    if k == 1 {
      // a closed pipe reads as the end of input
      mov_ri(a, RCX, 0)
    }
    place(a, ok_l)
    mov_rr(a, RAX, RCX)
    pop_r(a, R13)
    pop_r(a, R12)
    pop_r(a, RBX)
    ret(a)
  }
  place(a, os.exit)
  mov_rr(a, RCX, RDI)
  win_call(x, "ExitProcess")
  ud2(a)
}

// ---- entry point -----------------------------------------------------------------

fn rt_entry(x: XGen) {
  let a = x.a
  let v = rt_vars(x)
  if a.arch == ARCH_A64 {
    if x.os == OS_WINDOWS {
      // x28 (RSP) = sp - 1 MiB: the system's calls and exception dispatch keep using the top
      a_ins(a, 0xD1400000 | (256 << 10) | (31 << 5) | 28)
    } else {
      a_ins(a, 0x91000000 | (31 << 5) | 28)                               // x28 (RSP) = sp
    }
  }
  x_lea_d(x, R15, SECT_BSS, x.g_tcb)
  if x.os == OS_LINUX {
    // argc and argv are on the initial stack
    x_store_d(x, SECT_BSS, v.argv, RSP)
    // heap: mmap(0, HEAP_RESERVE, read|write, private|anonymous|noreserve, -1, 0)
    mov_ri(a, RDI, 0)
    mov_ri(a, RSI, HEAP_RESERVE)
    mov_ri(a, RDX, 3)
    mov_ri(a, R10, 16418)
    mov_ri(a, R8, -1)
    mov_ri(a, R9, 0)
    mov_ri(a, RAX, 9)
    syscall_op(a)
    x_store_d(x, SECT_BSS, v.heap_ptr, RAX)
    x_store_d(x, SECT_BSS, v.heap_base, RAX)
    mov_ri(a, RCX, HEAP_RESERVE)
    alu_rr(a, ALU_ADD, RAX, RCX)
    x_store_d(x, SECT_BSS, v.heap_commit, RAX)
    x_store_d(x, SECT_BSS, v.heap_end, RAX)
    // a stack of 32 MiB of our own
    mov_ri(a, RDI, 0)
    mov_ri(a, RSI, 33554432)
    mov_ri(a, RDX, 3)
    mov_ri(a, R10, 16418)
    mov_ri(a, R8, -1)
    mov_ri(a, R9, 0)
    mov_ri(a, RAX, 9)
    syscall_op(a)
    lea(a, RCX, RAX, 262144)
    store(a, R15, TCB_LIMIT, RCX)
    mov_ri(a, RCX, 33554432)
    alu_rr(a, ALU_ADD, RAX, RCX)
    mov_rr(a, RSP, RAX)
    store(a, R15, TCB_TOP, RAX)
  } else {
    // the main thread's stack is reserved and committed by the PE header
    sub_ri(a, RSP, 8)
    store(a, R15, TCB_TOP, RSP)
    mov_rr(a, RAX, RSP)
    mov_ri(a, RCX, 33554432 - 524288)
    alu_rr(a, ALU_SUB, RAX, RCX)
    store(a, R15, TCB_LIMIT, RAX)
    // heap: VirtualAlloc(0, HEAP_RESERVE, MEM_RESERVE, PAGE_NOACCESS)
    mov_ri(a, RCX, 0)
    mov_ri(a, RDX, HEAP_RESERVE)
    mov_ri(a, R8, 8192)
    mov_ri(a, R9, 1)
    win_call(x, "VirtualAlloc")
    test_rr(a, RAX, RAX)
    jcc(a, CC_E, x.trap_labels[XT_OOM])
    x_store_d(x, SECT_BSS, v.heap_ptr, RAX)
    x_store_d(x, SECT_BSS, v.heap_base, RAX)
    x_store_d(x, SECT_BSS, v.heap_commit, RAX)
    mov_ri(a, RCX, HEAP_RESERVE)
    alu_rr(a, ALU_ADD, RAX, RCX)
    x_store_d(x, SECT_BSS, v.heap_end, RAX)
    win_args(x)
  }
  rt_install_crash(x)
  mov_ri(a, RAX, GC_MIN_LIMIT)
  store(a, R15, TCB_GCLIMIT, RAX)
  // the main thread's mark stack
  x_lea_d(x, RAX, SECT_BSS, gc_vars(x).mstack)
  store(a, R15, TCB_MSTACK, RAX)
  mov_ri(a, RCX, 8 * GC_STACK)
  alu_rr(a, ALU_ADD, RAX, RCX)
  store(a, R15, TCB_MEND, RAX)
  // the start function (heap constants), then main
  if x.m.start >= 0 { call_l(a, x.fn_labels[x.m.start]) }
  match map_get(x.m.exports, "_start") {
    some(fi) { call_l(a, x.fn_labels[fi]) }
    none { }
  }
  mov_ri(a, RDI, 0)
  call_l(a, os_labels(x).exit)
}

// Windows: builds an argument block like Linux's initial stack (argc, then pointers
// to UTF-8 strings) from GetCommandLineW / CommandLineToArgvW.
fn win_args(x: XGen) {
  let a = x.a
  let v = rt_vars(x)
  win_call(x, "GetCommandLineW")
  mov_rr(a, RCX, RAX)
  x_lea_d(x, RDX, SECT_BSS, v.buf)
  win_call(x, "CommandLineToArgvW")
  mov_rr(a, R12, RAX)                    // wide argv
  x_load_d(x, R13, SECT_BSS, v.buf)
  mov32(a, R13, R13)                     // argc
  // block = argc, pointers, then the strings. It is memory of its own, outside the
  // collected heap (its first word is argc, which must never be read as an object header).
  lea(a, RDX, R13, 2)
  shift_i(a, 4, RDX, 3, true)
  mov_ri(a, RAX, 1048576)
  alu_rr(a, ALU_ADD, RDX, RAX)
  mov_ri(a, RCX, 0)
  mov_ri(a, R8, 12288)                   // MEM_COMMIT | MEM_RESERVE
  mov_ri(a, R9, 4)                       // PAGE_READWRITE
  win_call(x, "VirtualAlloc")
  test_rr(a, RAX, RAX)
  jcc(a, CC_E, x.trap_labels[XT_OOM])
  mov_rr(a, R14, RAX)                    // block
  x_store_d(x, SECT_BSS, v.argv, R14)
  store(a, R14, 0, R13)
  lea(a, RDI, R13, 2)
  shift_i(a, 4, RDI, 3, true)
  alu_rr(a, ALU_ADD, RDI, R14)           // where the next string goes
  mov_ri(a, RBX, 0)
  let loop_l = new_label(a)
  let done = new_label(a)
  place(a, loop_l)
  cmp_rr(a, RBX, R13)
  jcc(a, CC_GE, done)
  // pointer
  mov_rr(a, RAX, RBX)
  shift_i(a, 4, RAX, 3, true)
  alu_rr(a, ALU_ADD, RAX, R14)
  store(a, RAX, 8, RDI)
  // WideCharToMultiByte(CP_UTF8, 0, wide, -1, out, 65536, 0, 0)
  mov_ri(a, RCX, 65001)
  mov_ri(a, RDX, 0)
  mov_rr(a, RAX, RBX)
  shift_i(a, 4, RAX, 3, true)
  alu_rr(a, ALU_ADD, RAX, R12)
  load(a, R8, RAX, 0)
  mov_ri(a, R9, -1)
  mov_rr(a, R10, RDI)
  mov_ri(a, R11, 65536)
  if a.arch == ARCH_A64 {
    a64_win_call(x, "WideCharToMultiByte", 8, true)
  } else {
    push_r(a, RBP)
    mov_rr(a, RBP, RSP)
    alu_ri(a, ALU_AND, RSP, -16)
    sub_ri(a, RSP, 64)
    store(a, RSP, 32, R10)
    store(a, RSP, 40, R11)
    mov_ri(a, RAX, 0)
    store(a, RSP, 48, RAX)
    store(a, RSP, 56, RAX)
    x_call_import(x, "WideCharToMultiByte")
    mov_rr(a, RSP, RBP)
    pop_r(a, RBP)
  }
  alu_rr(a, ALU_ADD, RDI, RAX)           // the count includes the terminating zero
  add_ri(a, RBX, 1)
  jmp(a, loop_l)
  place(a, done)
}

// ---- helpers ---------------------------------------------------------------------

fn rt_runtime(x: XGen) {
  let a = x.a
  let v = rt_vars(x)
  rt_os(x)
  if a.arch == ARCH_A64 { rt_a64_sys(x) }

  // commit(RDI = address): the heap is usable below it (Windows commits as needed)
  place(a, x.rt_commit)
  if x.os == OS_WINDOWS {
    let done = new_label(a)
    let more = new_label(a)
    place(a, more)
    x_load_d(x, R9, SECT_BSS, v.heap_commit)
    cmp_rr(a, RDI, R9)
    jcc(a, CC_BE, done)
    push_r(a, RDI)
    push_r(a, RDI)
    // VirtualAlloc(commit, step, MEM_COMMIT, PAGE_READWRITE)
    mov_rr(a, RCX, R9)
    mov_ri(a, RDX, WIN_COMMIT_STEP)
    mov_ri(a, R8, 4096)
    mov_ri(a, R9, 4)
    win_call(x, "VirtualAlloc")
    pop_r(a, RDI)
    pop_r(a, RDI)
    test_rr(a, RAX, RAX)
    jcc(a, CC_E, x.trap_labels[XT_OOM])
    mov_ri(a, RCX, WIN_COMMIT_STEP)
    alu_rr(a, ALU_ADD, RAX, RCX)
    x_store_d(x, SECT_BSS, v.heap_commit, RAX)
    jmp(a, more)
    place(a, done)
  }
  ret(a)
  rt_gc(x)
  if has_fn(x, "__natx_thread_start") { rt_thr(x, unwrap(map_get(x.import_slots, "#types"))) }

  // memmove(RDI = destination, RSI = source, RCX = bytes)
  place(a, x.rt_memmove)
  let backward = new_label(a)
  cmp_rr(a, RDI, RSI)
  jcc(a, CC_A, backward)
  rep_movsb(a)
  ret(a)
  place(a, backward)
  lea(a, RSI, RSI, -1)
  alu_rr(a, ALU_ADD, RSI, RCX)
  lea(a, RDI, RDI, -1)
  alu_rr(a, ALU_ADD, RDI, RCX)
  rep_movsb_back(a)
  ret(a)

  // subtype(RCX = type of the object, RDX = wanted type): ZF set if it is one
  place(a, x.rt_subtype)
  let loop_l = new_label(a)
  let no = new_label(a)
  place(a, loop_l)
  alu_rr32(a, ALU_CMP, RCX, RDX)
  let yes = new_label(a)
  jcc(a, CC_E, yes)
  x_lea_d(x, R11, SECT_DATA, x.g_supers)
  shift_i(a, 4, RCX, 2, true)
  alu_rr(a, ALU_ADD, RCX, R11)
  load32s(a, RCX, RCX, 0)
  cmp_ri(a, RCX, -1)
  jcc(a, CC_E, no)
  jmp(a, loop_l)
  place(a, yes)
  ret(a)
  place(a, no)
  mov_ri(a, RCX, 1)
  test_rr(a, RCX, RCX)
  ret(a)
}

// ---- traps -------------------------------------------------------------------------

fn trap_texts() -> [Str] {
  return ["runtime error", "integer overflow", "division by zero", "index out of bounds",
    "pop from empty array", "unwrap of none", "panic", "shift amount out of range (must be 0..63)", "invalid array length",
    "float out of Int range (or NaN) in Int(x)", "stack overflow (recursion too deep)", "out of memory",
    "unreachable code reached", "null reference", "invalid memory access", "invalid conversion to integer",
    "invalid cast", "crash (invalid memory access or instruction)"]
}

// The message: "<file>: runtime error: <text>[ at line N | at <file>:N][: <panic text>]",
// on standard error, then exit status 3.
fn rt_traps(x: XGen) {
  let a = x.a
  let v = rt_vars(x)
  let texts = trap_texts()
  // the texts and the file names as (offset, length) tables in the data
  let tt: [Int] = []
  for t in texts {
    let off = data_str(x, t)
    for k in 0..4 { push(tt, (off >> (8 * k)) & 255) }
    for k in 0..4 { push(tt, (len(t) >> (8 * k)) & 255) }
  }
  let t_table = data_add(x, tt)
  let ft: [Int] = []
  var names = x.files
  if len(names) == 0 { names = ["program"] }
  for name in names {
    let off = data_str(x, name)
    for k in 0..4 { push(ft, (off >> (8 * k)) & 255) }
    for k in 0..4 { push(ft, (len(name) >> (8 * k)) & 255) }
  }
  let f_table = data_add(x, ft)
  let n_files = len(names)
  let rt_err = data_str(x, ": runtime error: ")
  let at_line = data_str(x, " at line ")
  let at_ = data_str(x, " at ")

  let common = new_label(a)
  // a crash (access violation, illegal instruction): a fault of the program itself, so a
  // bug of the compiler; reported like a trap, with the call path from the faulting frame
  place(a, x.crash_l)
  // RDI = context: RBP, R15 and the instruction pointer of the faulting code (offsets below)
  if x.os == OS_WINDOWS && a.arch == ARCH_A64 {
    // ARM64 CONTEXT: X0..X28 from 8, Fp 240, Lr 248, Sp 256, Pc 264
    load(a, RBP, RDI, 240)
    load(a, R15, RDI, 8 + 8 * 23)
    load(a, RAX, RDI, 264)
  } else if x.os == OS_WINDOWS {
    load(a, RBP, RDI, 160)
    load(a, R15, RDI, 240)
    load(a, RAX, RDI, 248)
  } else if a.arch == ARCH_A64 {
    // ucontext: uc_mcontext at 176, regs[31] from 184, then sp and pc
    load(a, RBP, RDI, 184 + 8 * 29)
    load(a, R15, RDI, 184 + 8 * 23)
    load(a, RAX, RDI, 184 + 8 * 32)
  } else {
    load(a, RBP, RDI, 40 + 8 * 10)
    load(a, R15, RDI, 40 + 8 * 7)
    load(a, RAX, RDI, 40 + 8 * 16)
  }
  lea_label(a, RCX, x.code_start)
  alu_rr(a, ALU_SUB, RAX, RCX)
  x_store_d(x, SECT_BSS, rt_vars(x).buf + 8000, RAX)
  load(a, RSP, R15, TCB_LIMIT)
  mov_ri(a, RBX, 17)
  mov_ri(a, R14, 0)
  jmp(a, common)
  // machine traps: RBX = text index, R14 = location (none)
  let machine = [-1, 13, 3, 14, 2, 1, 15, 16, 10, 11]
  for k in 0..XT_COUNT {
    place(a, x.trap_labels[k])
    if k == XT_UNREACHABLE {
      load32(a, RBX, R15, TCB_G0)
      load32(a, R14, R15, TCB_G0 + 8)
      let known = new_label(a)
      test_rr(a, RBX, RBX)
      jcc(a, CC_NE, known)
      mov_ri(a, RBX, 12)
      place(a, known)
    } else {
      mov_ri(a, RBX, machine[k])
      mov_ri(a, R14, 0)
    }
    if k == XT_STACK {
      // room to run the message code
      load(a, RSP, R15, TCB_LIMIT)
    }
    jmp(a, common)
  }
  place(a, common)
  alu_ri(a, ALU_AND, RSP, -16)
  let first = new_label(a)
  mov_ri(a, RAX, 1)
  x_lea_d(x, R11, SECT_BSS, thr_vars(x).trap)
  xchg_m32(a, R11, 0, RAX)
  test_rr32(a, RAX, RAX)
  jcc(a, CC_E, first)
  let forever = new_label(a)
  place(a, forever)
  if x.os == OS_WINDOWS {
    mov_ri(a, RCX, 1000)
    win_call(x, "Sleep")
  } else {
    mov_ri(a, RAX, 34)                   // pause
    syscall_op(a)
  }
  jmp(a, forever)
  place(a, first)
  // R12 = cursor in the message buffer
  x_lea_d(x, R12, SECT_BSS, v.buf)
  // file 0
  x_lea_d(x, R11, SECT_DATA, f_table)
  load32(a, RSI, R11, 0)
  load32(a, RCX, R11, 4)
  x_lea_d(x, RAX, SECT_DATA, 0)
  alu_rr(a, ALU_ADD, RSI, RAX)
  cat(x)
  x_lea_d(x, RSI, SECT_DATA, rt_err)
  mov_ri(a, RCX, 17)
  cat(x)
  // the text
  cmp_ri(a, RBX, len(texts))
  let in_range = new_label(a)
  jcc(a, CC_B, in_range)
  mov_ri(a, RBX, 0)
  place(a, in_range)
  x_lea_d(x, R11, SECT_DATA, t_table)
  mov_rr(a, RAX, RBX)
  shift_i(a, 4, RAX, 3, true)
  alu_rr(a, ALU_ADD, R11, RAX)
  load32(a, RSI, R11, 0)
  load32(a, RCX, R11, 4)
  x_lea_d(x, RAX, SECT_DATA, 0)
  alu_rr(a, ALU_ADD, RSI, RAX)
  cat(x)
  // a crash: the offset of the faulting instruction in the code
  let not_crash = new_label(a)
  cmp_ri(a, RBX, 17)
  jcc(a, CC_NE, not_crash)
  let at_code = data_str(x, " at machine code offset ")
  x_lea_d(x, RSI, SECT_DATA, at_code)
  mov_ri(a, RCX, 24)
  cat(x)
  x_load_d(x, RAX, SECT_BSS, rt_vars(x).buf + 8000)
  cat_dec(x)
  place(a, not_crash)
  // the location: line = loc & 0xfffff, file = loc >> 20
  let no_line = new_label(a)
  mov_rr(a, R13, R14)
  alu_ri(a, ALU_AND, R13, 1048575)
  jcc(a, CC_E, no_line)
  shift_i(a, 5, R14, 20, true)
  let plain = new_label(a)
  let num = new_label(a)
  test_rr(a, R14, R14)
  jcc(a, CC_E, plain)
  cmp_ri(a, R14, n_files)
  jcc(a, CC_AE, plain)
  x_lea_d(x, RSI, SECT_DATA, at_)
  mov_ri(a, RCX, 4)
  cat(x)
  x_lea_d(x, R11, SECT_DATA, f_table)
  mov_rr(a, RAX, R14)
  shift_i(a, 4, RAX, 3, true)
  alu_rr(a, ALU_ADD, R11, RAX)
  load32(a, RSI, R11, 0)
  load32(a, RCX, R11, 4)
  x_lea_d(x, RAX, SECT_DATA, 0)
  alu_rr(a, ALU_ADD, RSI, RAX)
  cat(x)
  mov_ri(a, RAX, 58)
  store8(a, R12, 0, RAX)
  add_ri(a, R12, 1)
  jmp(a, num)
  place(a, plain)
  x_lea_d(x, RSI, SECT_DATA, at_line)
  mov_ri(a, RCX, 9)
  cat(x)
  place(a, num)
  mov_rr(a, RAX, R13)
  cat_dec(x)
  place(a, no_line)
  // a panic's text: memory[1024 ..], its length at memory[24]
  let not_panic = new_label(a)
  cmp_ri(a, RBX, 6)
  jcc(a, CC_NE, not_panic)
  mov_ri(a, RAX, 58)
  store8(a, R12, 0, RAX)
  mov_ri(a, RAX, 32)
  store8(a, R12, 1, RAX)
  add_ri(a, R12, 2)
  mov_rr(a, RSI, R15)
  load32(a, RCX, RSI, 24)
  cmp_ri(a, RCX, 3072)
  let short_l = new_label(a)
  jcc(a, CC_BE, short_l)
  mov_ri(a, RCX, 3072)
  place(a, short_l)
  add_ri(a, RSI, 1024)
  let ploop = new_label(a)
  let pdone = new_label(a)
  let pnl = new_label(a)
  let pctl = new_label(a)
  let pput = new_label(a)
  place(a, ploop)
  test_rr(a, RCX, RCX)
  jcc(a, CC_E, pdone)
  load8(a, RAX, RSI, 0)
  cmp_ri(a, RAX, 10)
  jcc(a, CC_E, pnl)
  cmp_ri(a, RAX, 9)
  jcc(a, CC_E, pput)
  cmp_ri(a, RAX, 32)
  jcc(a, CC_B, pctl)
  cmp_ri(a, RAX, 127)
  jcc(a, CC_E, pctl)
  jmp(a, pput)
  place(a, pnl)
  mov_ri(a, RAX, 92)
  store8(a, R12, 0, RAX)
  add_ri(a, R12, 1)
  mov_ri(a, RAX, 110)
  jmp(a, pput)
  place(a, pctl)
  mov_ri(a, RAX, 63)
  place(a, pput)
  store8(a, R12, 0, RAX)
  add_ri(a, R12, 1)
  add_ri(a, RSI, 1)
  sub_ri(a, RCX, 1)
  jmp(a, ploop)
  place(a, pdone)
  place(a, not_panic)
  mov_ri(a, RAX, 10)
  store8(a, R12, 0, RAX)
  add_ri(a, R12, 1)
  if (x.flags & 8) != 0 && len(x.call_ret) > 0 { rt_call_path(x, f_table, n_files) }
  // write it all to standard error, then exit 3
  x_lea_d(x, RSI, SECT_BSS, v.buf)
  mov_rr(a, RDX, R12)
  alu_rr(a, ALU_SUB, RDX, RSI)
  mov_ri(a, RDI, 2)
  let os = os_labels(x)
  call_l(a, os.write)
  mov_ri(a, RDI, 3)
  call_l(a, os.exit)
}

// appends RCX bytes from RSI at R12 (inline)
fn cat(x: XGen) {
  let a = x.a
  mov_rr(a, RDI, R12)
  alu_rr(a, ALU_ADD, R12, RCX)
  rep_movsb(a)
}

// appends the decimal digits of RAX (>= 0) at R12 (inline)
fn cat_dec(x: XGen) {
  let a = x.a
  // digits are produced backwards on the stack
  mov_rr(a, R8, RSP)
  mov_ri(a, RCX, 10)
  let dl = new_label(a)
  place(a, dl)
  mov_ri(a, RDX, 0)
  div_r(a, RCX)
  add_ri(a, RDX, 48)
  sub_ri(a, RSP, 1)
  store8(a, RSP, 0, RDX)
  test_rr(a, RAX, RAX)
  jcc(a, CC_NE, dl)
  let cl = new_label(a)
  let cd = new_label(a)
  place(a, cl)
  cmp_rr(a, RSP, R8)
  jcc(a, CC_E, cd)
  load8(a, RAX, RSP, 0)
  store8(a, R12, 0, RAX)
  add_ri(a, R12, 1)
  add_ri(a, RSP, 1)
  jmp(a, cl)
  place(a, cd)
}

// ---- host functions (WASI) -------------------------------------------------------------

// loads host-function argument i (an i32) into r
fn harg(x: XGen, r: Int, i: Int) { load32(x.a, r, RBP, 16 + 8 * i) }

// r = address in linear memory of [r, r + n) where n is in register nr; returns
// EFAULT (21) from the host function when out of range
fn hmem(x: XGen, r: Int, nr: Int, fault: Int) {
  let a = x.a
  mov_rr(a, R11, r)
  alu_rr(a, ALU_ADD, R11, nr)
  cmp_ri(a, R11, 65536)
  jcc(a, CC_A, fault)
  alu_rr(a, ALU_ADD, r, R15)
}

fn rt_import(x: XGen, i: Int, name: Str) {
  let a = x.a
  let v = rt_vars(x)
  let os = os_labels(x)
  place(a, x.fn_labels[i])
  push_r(a, RBP)
  mov_rr(a, RBP, RSP)
  push_r(a, RBX)
  push_r(a, R12)
  push_r(a, R13)
  push_r(a, R14)
  let out = new_label(a)
  let fault = new_label(a)
  if has_fn(x, "__natx_thread_start") && rt_thr_import(x, name) {
    // a thread routine (xthr.ink)
  } else if name == "fd_write" || name == "fd_read" {
    // (fd, iovs, iovs_len, n_ptr): one buffer after another
    mov_ri(a, R12, 0)                    // total
    harg(x, R13, 1)                      // iovs
    harg(x, R14, 2)                      // count
    let loop_l = new_label(a)
    let done = new_label(a)
    place(a, loop_l)
    test_rr(a, R14, R14)
    jcc(a, CC_E, done)
    mov_rr(a, R11, R15)
    mov_rr(a, RAX, R13)
    add_ri(a, RAX, 8)
    cmp_ri(a, RAX, 65536)
    jcc(a, CC_A, fault)
    alu_rr(a, ALU_ADD, R11, R13)
    load32(a, RSI, R11, 0)
    load32(a, RDX, R11, 4)
    mov_rr(a, RBX, RDX)
    hmem(x, RSI, RDX, fault)
    harg(x, RDI, 0)
    if name == "fd_write" { call_l(a, os.write) } else { call_l(a, os.read) }
    test_rr(a, RAX, RAX)
    let io_err = new_label(a)
    jcc(a, CC_S, io_err)
    alu_rr(a, ALU_ADD, R12, RAX)
    cmp_rr(a, RAX, RBX)
    jcc(a, CC_NE, done)
    add_ri(a, R13, 8)
    sub_ri(a, R14, 1)
    jmp(a, loop_l)
    place(a, io_err)
    mov_ri(a, RAX, 29)
    jmp(a, out)
    place(a, done)
    harg(x, RAX, 3)
    mov_ri(a, RCX, 4)
    hmem(x, RAX, RCX, fault)
    store32(a, RAX, 0, R12)
    mov_ri(a, RAX, 0)
  } else if name == "proc_exit" {
    harg(x, RDI, 0)
    call_l(a, os.exit)
  } else if name == "args_sizes_get" || name == "args_get" {
    // from the argument block (argc, pointers to zero-terminated strings)
    x_load_d(x, R13, SECT_BSS, v.argv)
    load(a, R14, R13, 0)                 // argc
    if name == "args_sizes_get" {
      harg(x, RAX, 0)
      mov_ri(a, RCX, 4)
      hmem(x, RAX, RCX, fault)
      store32(a, RAX, 0, R14)
      // total size of the strings
      mov_ri(a, R12, 0)
      mov_ri(a, RBX, 0)
      let sl = new_label(a)
      let sd = new_label(a)
      place(a, sl)
      cmp_rr(a, RBX, R14)
      jcc(a, CC_GE, sd)
      mov_rr(a, RAX, RBX)
      shift_i(a, 4, RAX, 3, true)
      alu_rr(a, ALU_ADD, RAX, R13)
      load(a, RSI, RAX, 8)
      let cl = new_label(a)
      place(a, cl)
      load8(a, RAX, RSI, 0)
      add_ri(a, RSI, 1)
      add_ri(a, R12, 1)
      test_rr(a, RAX, RAX)
      jcc(a, CC_NE, cl)
      add_ri(a, RBX, 1)
      jmp(a, sl)
      place(a, sd)
      harg(x, RAX, 1)
      mov_ri(a, RCX, 4)
      hmem(x, RAX, RCX, fault)
      store32(a, RAX, 0, R12)
    } else {
      // pointers at argv_ptr, strings at buf_ptr
      harg(x, R12, 1)                    // next string offset in memory
      mov_ri(a, RBX, 0)
      let sl = new_label(a)
      let sd = new_label(a)
      place(a, sl)
      cmp_rr(a, RBX, R14)
      jcc(a, CC_GE, sd)
      harg(x, RAX, 0)
      lea(a, RCX, RBX, 0)
      shift_i(a, 4, RCX, 2, true)
      alu_rr(a, ALU_ADD, RAX, RCX)
      mov_ri(a, RCX, 4)
      hmem(x, RAX, RCX, fault)
      store32(a, RAX, 0, R12)
      mov_rr(a, RAX, RBX)
      shift_i(a, 4, RAX, 3, true)
      alu_rr(a, ALU_ADD, RAX, R13)
      load(a, RSI, RAX, 8)
      let cl = new_label(a)
      place(a, cl)
      mov_rr(a, RDI, R12)
      mov_ri(a, RCX, 1)
      hmem(x, RDI, RCX, fault)
      load8(a, RAX, RSI, 0)
      store8(a, RDI, 0, RAX)
      add_ri(a, RSI, 1)
      add_ri(a, R12, 1)
      test_rr(a, RAX, RAX)
      jcc(a, CC_NE, cl)
      add_ri(a, RBX, 1)
      jmp(a, sl)
      place(a, sd)
    }
    mov_ri(a, RAX, 0)
  } else if name == "clock_time_get" {
    // (id, precision, time_ptr): nanoseconds; id 0 is the wall clock, 1 monotonic
    sub_ri(a, RSP, 32)
    harg(x, RBX, 0)
    if x.os == OS_LINUX {
      mov_rr(a, RDI, RBX)
      mov_rr(a, RSI, RSP)
      mov_ri(a, RAX, 228)
      syscall_op(a)
      load(a, RAX, RSP, 0)
      imul_rri(a, RAX, RAX, 1000000000)
      alu_rm(a, ALU_ADD, RAX, RSP, 8)
    } else {
      let mono = new_label(a)
      let have = new_label(a)
      test_rr(a, RBX, RBX)
      jcc(a, CC_NE, mono)
      mov_rr(a, RCX, RSP)
      win_call(x, "GetSystemTimePreciseAsFileTime")
      load(a, RAX, RSP, 0)
      mov_ri(a, RCX, 116444736000000000)
      alu_rr(a, ALU_SUB, RAX, RCX)
      imul_rri(a, RAX, RAX, 100)
      jmp(a, have)
      place(a, mono)
      mov_rr(a, RCX, RSP)
      win_call(x, "QueryPerformanceCounter")
      lea(a, RCX, RSP, 8)
      win_call(x, "QueryPerformanceFrequency")
      load(a, RAX, RSP, 0)
      if a.arch == ARCH_A64 {
        // (counter / f) * 1e9 + (counter % f) * 1e9 / f: no 128-bit division on AArch64
        load(a, RCX, RSP, 8)
        a_ins(a, 0x9AC00800 | (1 << 16) | (0 << 5) | A_X16)                  // udiv x16, x0, x1
        a_ins(a, 0x9B008000 | (1 << 16) | (0 << 10) | (A_X16 << 5) | A_X17)  // msub x17, x16, x1, x0
        a64_imm(a, 2, 1000000000)
        a_ins(a, 0x9B007C00 | (2 << 16) | (A_X16 << 5) | A_X16)              // mul x16, x16, x2
        a_ins(a, 0x9B007C00 | (2 << 16) | (A_X17 << 5) | A_X17)              // mul x17, x17, x2
        a_ins(a, 0x9AC00800 | (1 << 16) | (A_X17 << 5) | A_X17)              // udiv x17, x17, x1
        a_ins(a, 0x8B000000 | (A_X17 << 16) | (A_X16 << 5) | 0)              // add x0, x16, x17
      } else {
        mov_ri(a, RCX, 1000000000)
        grp3(a, 4, RCX, true)            // rdx:rax = counter * 1e9
        load(a, RCX, RSP, 8)
        div_r(a, RCX)
      }
      place(a, have)
    }
    mov_rr(a, R12, RAX)
    load32(a, RAX, RBP, 16 + 16)
    mov_ri(a, RCX, 8)
    hmem(x, RAX, RCX, fault)
    store(a, RAX, 0, R12)
    mov_ri(a, RAX, 0)
  } else if name == "random_get" {
    harg(x, RSI, 0)
    harg(x, RDX, 1)
    mov_rr(a, R12, RDX)
    hmem(x, RSI, RDX, fault)
    if x.os == OS_LINUX {
      mov_rr(a, R13, RSI)
      let rl = new_label(a)
      let rd = new_label(a)
      place(a, rl)
      test_rr(a, R12, R12)
      jcc(a, CC_E, rd)
      mov_rr(a, RDI, R13)
      mov_rr(a, RSI, R12)
      mov_ri(a, RDX, 0)
      mov_ri(a, RAX, 318)
      syscall_op(a)
      test_rr(a, RAX, RAX)
      let bad = new_label(a)
      jcc(a, CC_LE, bad)
      alu_rr(a, ALU_ADD, R13, RAX)
      alu_rr(a, ALU_SUB, R12, RAX)
      jmp(a, rl)
      place(a, bad)
      mov_ri(a, RAX, 29)
      jmp(a, out)
      place(a, rd)
    } else {
      mov_rr(a, RCX, RSI)
      mov_rr(a, RDX, R12)
      win_call(x, "SystemFunction036")
      let good = new_label(a)
      test_rr32(a, RAX, RAX)
      jcc(a, CC_NE, good)
      mov_ri(a, RAX, 29)
      jmp(a, out)
      place(a, good)
    }
    mov_ri(a, RAX, 0)
  } else if name == "ink_sys" {
    if x.os == OS_LINUX {
      load(a, RAX, RBP, 16)
      load(a, RDI, RBP, 24)
      load(a, RSI, RBP, 32)
      load(a, RDX, RBP, 40)
      load(a, R10, RBP, 48)
      load(a, R8, RBP, 56)
      load(a, R9, RBP, 64)
      syscall_op(a)
    } else {
      mov_ri(a, RAX, -38)
    }
  } else if name == "ink_win" {
    if x.os == OS_WINDOWS {
      // (number, a1 .. a10): the function's address is in the import table
      let table: [Int] = []
      for n in win_api_names() {
        // (a socket function of a program without sockets is never called)
        let off = map_get(x.import_slots, win_api_bare(n)) ?? 0
        for k in 0..4 { push(table, (off >> (8 * k)) & 255) }
      }
      let t_off = data_add(x, table)
      if a.arch == ARCH_A64 {
        a64_win_dispatch(x, t_off)
      } else {
        alu_ri(a, ALU_AND, RSP, -16)
        sub_ri(a, RSP, 96)
        for j in 5..11 {
          load(a, RAX, RBP, 16 + 8 * j)
          store(a, RSP, 32 + 8 * (j - 5), RAX)
        }
        load(a, RCX, RBP, 24)
        load(a, RDX, RBP, 32)
        load(a, R8, RBP, 40)
        load(a, R9, RBP, 48)
        load(a, RAX, RBP, 16)
        shift_i(a, 4, RAX, 2, true)
        x_lea_d(x, R11, SECT_DATA, t_off)
        alu_rr(a, ALU_ADD, R11, RAX)
        load32(a, RAX, R11, 0)
        x_lea_d(x, R11, SECT_DATA, 0)
        alu_rr(a, ALU_ADD, R11, RAX)
        call_mem(a, R11)
      }
    } else {
      mov_ri(a, RAX, 0)
    }
  } else if name == "ink_mem_addr" {
    mov_rr(a, RAX, R15)
    alu_rm(a, ALU_ADD, RAX, RBP, 16)
  } else if name == "ink_native_flags" {
    mov_ri(a, RAX, x.flags)
  } else if name == "ink_dl_sym" {
    // Linux programs linked dynamically: dlopen (0) or dlsym (1); 0 otherwise
    if len(x.dynsyms) > 0 {
      load(a, RCX, RBP, 16)
      shift_i(a, 4, RCX, 3, true)
      x_lea_d(x, RAX, SECT_DATA, x.g_got)
      alu_rr(a, ALU_ADD, RAX, RCX)
      load(a, RAX, RAX, 0)
    } else {
      mov_ri(a, RAX, 0)
    }
  } else if name == "ink_call_ptr" && a.arch == ARCH_A64 {
    // (address, a1 .. a8): AArch64 C convention, a1..a8 in x0..x7, on the system's stack;
    // C keeps x19..x29 and d8..d15, and may change v6 and v7 (our XMM6, XMM7)
    a_ins(a, 0xA9BE1FE6)                                                     // stp x6, x7, [sp, #-32]!
    a_ins(a, 0x6D011FE6)                                                     // stp d6, d7, [sp, #16]
    a64_ldst(a, A_LDR64, 8, A_X16, 29, 16)
    for j in 1..9 { a64_ldst(a, A_LDR64, 8, j - 1, 29, 16 + 8 * j) }
    a_ins(a, 0xD63F0000 | (A_X16 << 5))                                      // blr x16
    a_ins(a, 0x6D411FE6)                                                     // ldp d6, d7, [sp, #16]
    a_ins(a, 0xA8C21FE6)                                                     // ldp x6, x7, [sp], #32
  } else if name == "ink_call_ptr" {
    // (address, a1 .. a8)
    if x.os != OS_WINDOWS {
      // C code may change every xmm register, and the caller keeps doubles in xmm6..xmm11:
      // they are kept below the saved RBX..R14 (RSP is RBP - 32 here)
      sub_ri(a, RSP, 64)
      for k in 0..6 { movsd_store(a, RBP, -40 - 8 * k, 6 + k) }
    }
    alu_ri(a, ALU_AND, RSP, -16)
    sub_ri(a, RSP, 64)
    if x.os == OS_WINDOWS {
      for j in 5..9 {
        load(a, RAX, RBP, 16 + 8 * j)
        store(a, RSP, 32 + 8 * (j - 5), RAX)
      }
      load(a, RCX, RBP, 24)
      load(a, RDX, RBP, 32)
      load(a, R8, RBP, 40)
      load(a, R9, RBP, 48)
    } else {
      load(a, RAX, RBP, 16 + 8 * 7)
      store(a, RSP, 0, RAX)
      load(a, RAX, RBP, 16 + 8 * 8)
      store(a, RSP, 8, RAX)
      load(a, RDI, RBP, 24)
      load(a, RSI, RBP, 32)
      load(a, RDX, RBP, 40)
      load(a, RCX, RBP, 48)
      load(a, R8, RBP, 56)
      load(a, R9, RBP, 64)
    }
    load(a, R11, RBP, 16)
    mov_ri(a, RAX, 0)                    // no vector registers for variadic functions
    call_r(a, R11)
    if x.os != OS_WINDOWS {
      for k in 0..6 { movsd_load(a, 6 + k, RBP, -40 - 8 * k) }
    }
  } else if name == "ink_state_addr" {
    x_lea_d(x, RAX, SECT_BSS, x.g_state)
  } else if name == "ink_poke8" || name == "ink_poke32" || name == "ink_poke64" {
    load(a, RCX, RBP, 16)
    load(a, RDX, RBP, 24)
    if name == "ink_poke8" { store8(a, RCX, 0, RDX) } else if name == "ink_poke32" { store32(a, RCX, 0, RDX) } else { store(a, RCX, 0, RDX) }
  } else if name == "ink_str_addr" {
    let null_l = new_label(a)
    load(a, RAX, RBP, 16)
    test_rr(a, RAX, RAX)
    jcc(a, CC_E, null_l)
    add_ri(a, RAX, 16)
    place(a, null_l)
  } else if name == "ink_argv_block" {
    x_load_d(x, RAX, SECT_BSS, v.argv)
  } else if name == "ink_heap_bytes" {
    load(a, RAX, R15, TCB_LIVE)
    alu_rm(a, ALU_ADD, RAX, R15, TCB_SINCE)
  } else if name == "ink_peek8" || name == "ink_peek32" || name == "ink_peek64" {
    load(a, RCX, RBP, 16)
    if name == "ink_peek8" { load8(a, RAX, RCX, 0) } else if name == "ink_peek32" { load32(a, RAX, RCX, 0) } else { load(a, RAX, RCX, 0) }
  } else {
    // not available yet in native programs
    mov_ri(a, RAX, 52)
  }
  jmp(a, out)
  place(a, fault)
  mov_ri(a, RAX, 21)
  place(a, out)
  lea(a, RSP, RBP, -32)
  pop_r(a, R14)
  pop_r(a, R13)
  pop_r(a, R12)
  pop_r(a, RBX)
  pop_r(a, RBP)
  ret(a)
}

// The call path of a trap: the frames from RBP outwards; each return address that is a call
// between functions of the program prints "  called from line N" (or "file:N"), innermost
// first. More than 15: the 12 innermost, "  ... K more calls ...", the 3 outermost.
fn rt_call_path(x: XGen, f_table: Int, n_files: Int) {
  let a = x.a
  let rets: [Int] = []
  for v in x.call_ret {
    for k in 0..4 { push(rets, (v >> (8 * k)) & 255) }
  }
  let locs: [Int] = []
  for v in x.call_loc {
    for k in 0..4 { push(locs, (v >> (8 * k)) & 255) }
  }
  let r_off = data_add(x, rets)
  let l_off = data_add(x, locs)
  let n = len(x.call_ret)
  let found = bss_alloc(x, 8 * 256)
  let called = data_str(x, "  called from ")
  let line_t = data_str(x, "line ")
  let more = data_str(x, "  ... ")
  let more2 = data_str(x, " more calls ...\n")
  // R13 = count found; RBX = frame
  mov_ri(a, R13, 0)
  mov_rr(a, RBX, RBP)
  let walk = new_label(a)
  let walked = new_label(a)
  place(a, walk)
  test_rr(a, RBX, RBX)
  jcc(a, CC_E, walked)
  alu_rm(a, ALU_CMP, RBX, R15, TCB_TOP)
  jcc(a, CC_AE, walked)
  cmp_ri(a, R13, 256)
  jcc(a, CC_AE, walked)
  load(a, RAX, RBX, 8)                   // return address
  lea_label(a, RCX, x.code_start)
  alu_rr(a, ALU_SUB, RAX, RCX)
  // a linear search of the table
  x_lea_d(x, RSI, SECT_DATA, r_off)
  mov_ri(a, RCX, 0)
  let search = new_label(a)
  let miss = new_label(a)
  let hit = new_label(a)
  place(a, search)
  cmp_ri(a, RCX, n)
  jcc(a, CC_AE, miss)
  load32(a, RDX, RSI, 0)
  cmp_rr(a, RDX, RAX)
  jcc(a, CC_E, hit)
  add_ri(a, RSI, 4)
  add_ri(a, RCX, 1)
  jmp(a, search)
  place(a, hit)
  x_lea_d(x, RSI, SECT_DATA, l_off)
  shift_i(a, 4, RCX, 2, true)
  alu_rr(a, ALU_ADD, RSI, RCX)
  load32(a, RAX, RSI, 0)
  x_lea_d(x, RDX, SECT_BSS, found)
  mov_rr(a, RCX, R13)
  shift_i(a, 4, RCX, 3, true)
  alu_rr(a, ALU_ADD, RDX, RCX)
  store(a, RDX, 0, RAX)
  add_ri(a, R13, 1)
  place(a, miss)
  // the next frame must be further out
  load(a, RAX, RBX, 0)
  cmp_rr(a, RAX, RBX)
  jcc(a, CC_BE, walked)
  mov_rr(a, RBX, RAX)
  jmp(a, walk)
  place(a, walked)
  // print: index R14 from 0 to R13 - 1, skipping the middle when there are more than 15
  mov_ri(a, R14, 0)
  let pl = new_label(a)
  let pd = new_label(a)
  let print_one = new_label(a)
  place(a, pl)
  cmp_rr(a, R14, R13)
  jcc(a, CC_AE, pd)
  cmp_ri(a, R13, 15)
  jcc(a, CC_BE, print_one)
  cmp_ri(a, R14, 12)
  jcc(a, CC_NE, print_one)
  // "  ... K more calls ..." with K = count - 15, then the last 3
  x_lea_d(x, RSI, SECT_DATA, more)
  mov_ri(a, RCX, 6)
  cat(x)
  lea(a, RAX, R13, -15)
  cat_dec(x)
  x_lea_d(x, RSI, SECT_DATA, more2)
  mov_ri(a, RCX, 16)
  cat(x)
  lea(a, R14, R13, -3)
  place(a, print_one)
  x_lea_d(x, RSI, SECT_DATA, called)
  mov_ri(a, RCX, 14)
  cat(x)
  x_lea_d(x, RDX, SECT_BSS, found)
  mov_rr(a, RCX, R14)
  shift_i(a, 4, RCX, 3, true)
  alu_rr(a, ALU_ADD, RDX, RCX)
  load(a, RAX, RDX, 0)
  push_r(a, RAX)
  push_r(a, RAX)
  shift_i(a, 5, RAX, 20, true)           // file
  let plain = new_label(a)
  let num = new_label(a)
  if n_files > 1 {
    test_rr(a, RAX, RAX)
    jcc(a, CC_E, plain)
    cmp_ri(a, RAX, n_files)
    jcc(a, CC_AE, plain)
    x_lea_d(x, R11, SECT_DATA, f_table)
    shift_i(a, 4, RAX, 3, true)
    alu_rr(a, ALU_ADD, R11, RAX)
    load32(a, RSI, R11, 0)
    load32(a, RCX, R11, 4)
    x_lea_d(x, RAX, SECT_DATA, 0)
    alu_rr(a, ALU_ADD, RSI, RAX)
    cat(x)
    mov_ri(a, RAX, 58)
    store8(a, R12, 0, RAX)
    add_ri(a, R12, 1)
    jmp(a, num)
  }
  place(a, plain)
  x_lea_d(x, RSI, SECT_DATA, line_t)
  mov_ri(a, RCX, 5)
  cat(x)
  place(a, num)
  pop_r(a, RAX)
  pop_r(a, RAX)
  alu_ri(a, ALU_AND, RAX, 1048575)
  cat_dec(x)
  mov_ri(a, RAX, 10)
  store8(a, R12, 0, RAX)
  add_ri(a, R12, 1)
  add_ri(a, R14, 1)
  jmp(a, pl)
  place(a, pd)
}

// Installs the crash handler: on Windows a vectored exception handler for access violations
// and illegal instructions; on Linux handlers for SIGSEGV, SIGBUS and SIGILL.
fn rt_install_crash(x: XGen) {
  let a = x.a
  let handler = new_label(a)
  let after = new_label(a)
  if x.os == OS_WINDOWS {
    mov_ri(a, RCX, 1)
    lea_label(a, RDX, handler)
    win_call(x, "AddVectoredExceptionHandler")
    jmp(a, after)
    // LONG handler(EXCEPTION_POINTERS* p): only faults of the program
    place(a, handler)
    if a.arch == ARCH_A64 { a64_mov(a, 1, 0) }   // the argument comes in x0
    load(a, RAX, RCX, 0)                 // the exception record
    load32(a, RDX, RAX, 0)
    mov_ri(a, R8, 3221225477)            // access violation
    cmp_rr(a, RDX, R8)
    let mine = new_label(a)
    jcc(a, CC_E, mine)
    mov_ri(a, R8, 3221225501)            // illegal instruction
    cmp_rr(a, RDX, R8)
    jcc(a, CC_E, mine)
    mov_ri(a, R8, 3221225725)            // stack overflow (guard page)
    cmp_rr(a, RDX, R8)
    jcc(a, CC_E, mine)
    mov_ri(a, RAX, 0)                    // EXCEPTION_CONTINUE_SEARCH
    os_ret(a)
    place(a, mine)
    load(a, RDI, RCX, 8)                 // the context record
    jmp(a, x.crash_l)
  } else {
    // rt_sigaction(sig, &act, 0, 8): act = handler, flags SA_SIGINFO | SA_ONSTACK | SA_RESTORER | SA_NODEFER,
    // restorer, mask; on an alternate stack (sigaltstack) so that a stack overflow can be reported too
    let st = x.g_state + 1040000
    // the alternate stack: 64 KiB in the runtime's region
    x_lea_d(x, RAX, SECT_BSS, x.g_state + 970000)
    x_store_d(x, SECT_BSS, st, RAX)
    x_lea_d(x, RDI, SECT_BSS, st)
    mov_ri(a, RAX, 0)
    store32(a, RDI, 8, RAX)
    mov_ri(a, RAX, 65536)
    store(a, RDI, 16, RAX)
    mov_ri(a, RSI, 0)
    mov_ri(a, RAX, 131)                  // sigaltstack
    syscall_op(a)
    let restorer = new_label(a)
    for sig in [11, 7, 4] {
      x_lea_d(x, RSI, SECT_BSS, st + 32)
      lea_label(a, RAX, handler)
      store(a, RSI, 0, RAX)
      mov_ri(a, RAX, 1275068420)          // SA_SIGINFO | SA_ONSTACK | SA_RESTORER | SA_NODEFER
      store(a, RSI, 8, RAX)
      lea_label(a, RAX, restorer)
      store(a, RSI, 16, RAX)
      store_i(a, RSI, 24, 0)
      mov_ri(a, RDI, sig)
      mov_ri(a, RDX, 0)
      mov_ri(a, R10, 8)
      mov_ri(a, RAX, 13)                 // rt_sigaction
      syscall_op(a)
    }
    jmp(a, after)
    place(a, restorer)
    mov_ri(a, RAX, 15)                   // rt_sigreturn (never reached: the handler does not return)
    syscall_op(a)
    // handler(sig, info, ucontext)
    place(a, handler)
    mov_rr(a, RDI, RDX)
    jmp(a, x.crash_l)
  }
  place(a, after)
}
