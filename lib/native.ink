// The runtime of the native back end (`ink build --target=native`), written in Ink.
// It is added to the prelude only for that target. Each `__nat_x` function takes the
// place of the host intrinsic `__x` (the C runtime's ink_x) and gives the same results,
// on top of Linux system calls (__sys) or Windows functions (__win), with buffers in
// the scratch memory (__mem_addr gives their address for the system).
//
// Scratch memory 0 .. 36863 belongs to the prelude; this file uses 39936 .. 65535.

// (file slots and background programs are in the runtime's shared region: see __nat_fds, __nat_bg)
const __N_PATH: Int = 40960         // a path, zero-terminated (up to 1024 bytes)
const __N_PART: Int = 42048         // one component of a path (up to 1024 bytes)
const __N_W1: Int = 43136           // UTF-16 path (Windows)
const __N_W2: Int = 45312           // UTF-16 root (Windows)
const __N_W3: Int = 47488           // UTF-16 final path of a handle (Windows)
const __N_TMP: Int = 49664          // structures for the system (up to 1024 bytes)
const __N_DIRKEY: Int = 50688       // the directory whose listing is kept (len, then bytes)
const __N_DIR: Int = 51776          // the kept listing: count (4), bytes used (4), then names
const __N_DIR_CAP: Int = 13760

// Windows functions: their numbers in compiler/xrt.ink (win_api_names)
const __W_CREATEFILE: Int = 0
const __W_CLOSEHANDLE: Int = 1
const __W_READFILE: Int = 2
const __W_WRITEFILE: Int = 3
const __W_GETFILETYPE: Int = 4
const __W_GETFILEINFO: Int = 5
const __W_FINALPATH: Int = 6
const __W_GETATTRS: Int = 7
const __W_SETEOF: Int = 8
const __W_SETPOINTER: Int = 9
const __W_SETFILEINFO: Int = 10
const __W_TOWIDE: Int = 11
const __W_TOUTF8: Int = 12
const __W_MKDIR: Int = 13
const __W_RMDIR: Int = 14
const __W_FINDFIRST: Int = 15
const __W_FINDNEXT: Int = 16
const __W_FINDCLOSE: Int = 17
const __W_LASTERROR: Int = 18
const __W_DELETEFILE: Int = 19
const __W_MOVEFILE: Int = 20
const __W_FULLPATH: Int = 21
const __W_FLUSH: Int = 22
const __W_GETENV: Int = 23
const __W_SETLASTERROR: Int = 24
const __W_SLEEP: Int = 25
const __W_PID: Int = 26
const __W_FILESIZE: Int = 27
const __W_TEMPPATH: Int = 28
const __W_TEMPNAME: Int = 29
const __W_CREATEPROCESS: Int = 30
const __W_WAIT: Int = 31
const __W_TERMINATE: Int = 32
const __W_EXITCODE: Int = 33
const __W_CREATEJOB: Int = 34
const __W_ASSIGNJOB: Int = 35
const __W_TERMINATEJOB: Int = 36
const __W_RESUME: Int = 37
const __W_INITATTRS: Int = 38
const __W_UPDATEATTR: Int = 39
const __W_DELETEATTRS: Int = 40
const __W_SETHANDLEINFO: Int = 41
const __W_STDHANDLE: Int = 42

const __N_PROC: Int = 37888         // structures for starting a program (1 KiB)

fn __nat_windows() -> Bool { return (__native_flags() & 2) != 0 }
fn __nat_trusted() -> Bool { return (__native_flags() & 1) != 0 }

// Most Windows functions return a 32-bit BOOL, DWORD or int, whose upper half in the
// register is undefined: __w0 .. __w4 and __wn keep the low 32 bits. Functions that
// return a handle (CreateFileW, FindFirstFileW) are called with __win itself.
fn __wn(f: Int, a: Int, b: Int, c: Int, d: Int, e: Int, g: Int, h: Int, i: Int) -> Int {
  return __win(f, a, b, c, d, e, g, h, i, 0, 0) & 4294967295
}
fn __w0(f: Int) -> Int { return __win(f, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0) & 4294967295 }
fn __w1(f: Int, a: Int) -> Int { return __win(f, a, 0, 0, 0, 0, 0, 0, 0, 0, 0) & 4294967295 }
fn __w2(f: Int, a: Int, b: Int) -> Int { return __win(f, a, b, 0, 0, 0, 0, 0, 0, 0, 0) & 4294967295 }
fn __w3(f: Int, a: Int, b: Int, c: Int) -> Int { return __win(f, a, b, c, 0, 0, 0, 0, 0, 0, 0) & 4294967295 }
fn __w4(f: Int, a: Int, b: Int, c: Int, d: Int) -> Int { return __win(f, a, b, c, d, 0, 0, 0, 0, 0, 0) & 4294967295 }

fn __s1(n: Int, a: Int) -> Int { return __sys(n, a, 0, 0, 0, 0, 0) }
fn __s2(n: Int, a: Int, b: Int) -> Int { return __sys(n, a, b, 0, 0, 0, 0) }
fn __s3(n: Int, a: Int, b: Int, c: Int) -> Int { return __sys(n, a, b, c, 0, 0, 0) }
fn __s4(n: Int, a: Int, b: Int, c: Int, d: Int) -> Int { return __sys(n, a, b, c, d, 0, 0) }

// Linux: errno (positive) of a system call's result, or 0
fn __nat_errno(r: Int) -> Int { return r < 0 && r > -4096 ? 0 - r : 0 }

// ---- file slots ----------------------------------------------------------------------

// the file slots: 64 of 16 bytes (handle, generation, in use) in the shared region
fn __nat_fds() -> Int { return __nat_st() + 457728 }

fn __nat_slot_handle(s: Int) -> Int { return __peek64(__nat_fds() + 16 * s) }
fn __nat_slot_used(s: Int) -> Bool { return __peek32(__nat_fds() + 16 * s + 12) != 0 }

// The slot of a file id (slot | generation << 6), or -1.
fn __nat_fd_slot(id: Int) -> Int {
  if id < 64 || id >= 1073741824 { return -1 }
  let s = id & 63
  if s < 4 || !__nat_slot_used(s) || __peek32(__nat_fds() + 16 * s + 8) != (id >> 6) { return -1 }
  return s
}

fn __nat_new_slot(handle: Int) -> Int {
  let _ = __lock()
  var s = 4
  while s < 64 && __nat_slot_used(s) { s += 1 }
  if s == 64 {
    let _ = __unlock()
    return -1
  }
  var gen = (__peek32(__nat_fds() + 16 * s + 8) + 1) & 16777215
  if gen == 0 { gen = 1 }
  __poke64(__nat_fds() + 16 * s, handle)
  __poke32(__nat_fds() + 16 * s + 8, gen)
  __poke32(__nat_fds() + 16 * s + 12, 1)
  __poke64(__nat_fbuf_len(s), 0)
  let _ = __unlock()
  return s | (gen << 6)
}

fn __nat_close_handle(h: Int) {
  if __nat_windows() { let _ = __w1(__W_CLOSEHANDLE, h) } else { let _ = __s1(3, h) }
}

// ---- paths -------------------------------------------------------------------------

// Copies the path at ptr..ptr+len to __N_PATH with a terminating zero. 0, or an error code.
fn __nat_copy_path(ptr: Int, n: Int) -> Int {
  if n <= 0 || n >= 1024 || ptr < 0 || ptr + n > 65536 { return 28 }
  for i in 0..n {
    let c = __load8(ptr + i)
    if c == 0 { return 28 }
    __mem8(__N_PATH + i, c)
  }
  __mem8(__N_PATH + n, 0)
  return 0
}

fn __nat_path_len() -> Int {
  var n = 0
  while __load8(__N_PATH + n) != 0 { n += 1 }
  return n
}

// The checks every sandboxed path gets: relative, no "\" or ":", no ".." part, and
// (Windows) no device name. 0 or 76.
fn __nat_check_path(n: Int) -> Int {
  if __load8(__N_PATH) == '/' { return 76 }
  for i in 0..n {
    let c = __load8(__N_PATH + i)
    if c == '\\' || c == ':' { return 76 }
  }
  var p = 0
  while p < n {
    var e = p
    while e < n && __load8(__N_PATH + e) != '/' { e += 1 }
    if e - p == 2 && __load8(__N_PATH + p) == '.' && __load8(__N_PATH + p + 1) == '.' { return 76 }
    if __nat_windows() && __nat_device_name(p, e - p) { return 76 }
    p = e + 1
  }
  return 0
}

// CON, NUL, COM1, LPT1, ... with any extension (Windows reserves these names)
fn __nat_device_name(p: Int, n: Int) -> Bool {
  var len_ = 0
  while len_ < n && __load8(__N_PATH + p + len_) != '.' { len_ += 1 }
  while len_ > 0 && (__load8(__N_PATH + p + len_ - 1) == ' ' || __load8(__N_PATH + p + len_ - 1) == '.') { len_ -= 1 }
  if len_ == 0 || len_ > 7 { return false }
  let b: [Int] = []
  for i in 0..len_ {
    var c = __load8(__N_PATH + p + i)
    if c >= 'a' && c <= 'z' { c -= 32 }
    push(b, c)
  }
  let base = from_bytes(b)
  if base == "CON" || base == "PRN" || base == "AUX" || base == "NUL" || base == "CONIN$" || base == "CONOUT$" { return true }
  if len_ == 4 && (substr(base, 0, 3) == "COM" || substr(base, 0, 3) == "LPT") && b[3] >= '0' && b[3] <= '9' { return true }
  return false
}

// ---- Linux: walking without links -----------------------------------------------------

// Linux errors of opening a directory part as path_open reports them
fn __nat_walk_error(e: Int) -> Int {
  if e == 2 { return 44 }
  if e == 40 || e == 20 { return 76 }
  if e == 13 { return 2 }
  return 29
}

// Opens the directory that holds the last part of the path at __N_PATH (n bytes),
// one component at a time from the current directory and never through a link;
// copies the last part to __N_PART. The directory's descriptor (>= 0), or minus an
// error code.
fn __nat_walk_parent(n: Int) -> Int {
  var dir = __s4(257, -100, __mem_addr(__nat_dot()), 589824, 0)
  if dir < 0 { return -29 }
  var p = 0
  while true {
    var e = p
    while e < n && __load8(__N_PATH + e) != '/' { e += 1 }
    for i in 0..e - p { __mem8(__N_PART + i, __load8(__N_PATH + p + i)) }
    __mem8(__N_PART + e - p, 0)
    var after = e
    while after + 1 < n && __load8(__N_PATH + after + 1) == '/' { after += 1 }
    if e >= n || after + 1 >= n { break }
    let part_len = e - p
    p = after + 1
    if part_len == 0 || (part_len == 1 && __load8(__N_PART) == '.') { continue }
    let next = __s4(257, dir, __mem_addr(__N_PART), 720896, 0)
    let _ = __s1(3, dir)
    if next < 0 { return 0 - __nat_walk_error(0 - next) }
    dir = next
  }
  return dir
}

// "." in scratch memory (for opening the current directory)
fn __nat_dot() -> Int {
  __mem8(__N_TMP + 1000, '.')
  __mem8(__N_TMP + 1001, 0)
  return __N_TMP + 1000
}

fn __nat_part_is_dot() -> Bool {
  let c = __load8(__N_PART)
  return c == 0 || (c == '.' && __load8(__N_PART + 1) == 0)
}

// fstat of a descriptor into __N_TMP: the mode, or -1
fn __nat_fstat_mode(fd: Int) -> Int {
  if __s2(5, fd, __mem_addr(__N_TMP)) != 0 { return -1 }
  return __load32(__N_TMP + 24)
}

// ---- Windows helpers ------------------------------------------------------------------

// Converts the zero-terminated UTF-8 at src to UTF-16 at dst, turning '/' into '\'.
// The number of UTF-16 units with the zero, or 0 if the text is not valid UTF-8.
fn __nat_wide(src: Int, dst: Int) -> Int {
  let n = __wn(__W_TOWIDE, 65001, 8, __mem_addr(src), -1, __mem_addr(dst), 1050, 0, 0)
  if n <= 0 { return 0 }
  for i in 0..n {
    if __load8(dst + 2 * i) == '/' && __load8(dst + 2 * i + 1) == 0 { __mem8(dst + 2 * i, '\\') }
  }
  return n
}

fn __nat_wlen(p: Int) -> Int {
  var n = 0
  while __load8(p + 2 * n) != 0 || __load8(p + 2 * n + 1) != 0 { n += 1 }
  return n
}

fn __nat_wlower(c: Int) -> Int { return c >= 'A' && c <= 'Z' ? c + 32 : c }

// The final path of the current directory at __N_W2. false on failure.
fn __nat_win_root() -> Bool {
  __mem8(__N_TMP + 1000, '.')
  __mem8(__N_TMP + 1001, 0)
  __mem8(__N_TMP + 1002, 0)
  __mem8(__N_TMP + 1003, 0)
  let d = __win(__W_CREATEFILE, __mem_addr(__N_TMP + 1000), 0, 7, 0, 3, 33554432, 0, 0, 0, 0)
  if d == -1 { return false }
  let n = __w4(__W_FINALPATH, d, __mem_addr(__N_W2), 1090, 0)
  let _ = __w1(__W_CLOSEHANDLE, d)
  return n > 0 && n < 1090
}

// Whether the real location of handle h is below (or, with `itself`, also equal to) the root at __N_W2.
fn __nat_win_inside(h: Int, itself: Bool) -> Bool {
  let fl = __w4(__W_FINALPATH, h, __mem_addr(__N_W3), 1090, 0)
  if fl <= 0 || fl >= 1090 { return false }
  var rn = __nat_wlen(__N_W2)
  if rn > 0 && __load8(__N_W2 + 2 * rn - 2) == '\\' && __load8(__N_W2 + 2 * rn - 1) == 0 { rn -= 1 }
  if fl < rn { return false }
  for i in 0..rn {
    let a = __load8(__N_W2 + 2 * i) | (__load8(__N_W2 + 2 * i + 1) << 8)
    let b = __load8(__N_W3 + 2 * i) | (__load8(__N_W3 + 2 * i + 1) << 8)
    if __nat_wlower(a) != __nat_wlower(b) { return false }
  }
  let next = __load8(__N_W3 + 2 * rn) | (__load8(__N_W3 + 2 * rn + 1) << 8)
  return next == '\\' || (itself && next == 0)
}

fn __nat_win_error(e: Int) -> Int {
  if e == 2 || e == 3 { return 44 }
  if e == 5 { return 2 }
  if e == 80 || e == 183 { return 20 }
  return 29
}

// Opens the existing regular file at __N_W1 with the given access, checked: a file on
// disk, not a link or directory, one name only, really inside the root at __N_W2. The
// handle, or minus an error code.
fn __nat_win_checked(access: Int) -> Int {
  let h = __win(__W_CREATEFILE, __mem_addr(__N_W1), access, 7, 0, 3, 2097280, 0, 0, 0, 0)
  if h == -1 { return 0 - __nat_win_error(__w0(__W_LASTERROR)) }
  let bad = __nat_win_bad(h)
  if bad != 0 {
    let _ = __w1(__W_CLOSEHANDLE, h)
    return 0 - bad
  }
  return h
}

// 0 if handle h is a plain file inside the root, else 31 (a directory) or 76
fn __nat_win_bad(h: Int) -> Int {
  for i in 0..52 { __mem8(__N_TMP + i, 0) }
  let disk = __w1(__W_GETFILETYPE, h) == 1
  let info = disk && __w2(__W_GETFILEINFO, h, __mem_addr(__N_TMP)) != 0
  let attrs = __load32(__N_TMP)
  if !info || (attrs & 1040) != 0 || __load32(__N_TMP + 40) != 1 || !__nat_win_inside(h, false) {
    return (attrs & 16) != 0 ? 31 : 76
  }
  return 0
}

// Deletes the file behind handle h (POSIX semantics where the system has them).
fn __nat_win_delete(h: Int) -> Bool {
  __mem32(__N_TMP, 3)
  if __w4(__W_SETFILEINFO, h, 21, __mem_addr(__N_TMP), 4) != 0 { return true }
  __mem32(__N_TMP, 1)
  return __w4(__W_SETFILEINFO, h, 4, __mem_addr(__N_TMP), 1) != 0
}

// ---- path_open ----------------------------------------------------------------------

// (ptr, len, oflags, rights) -> 0 with the new file id at memory[12], or an error code.
// oflags: 1 create, 4 only if new, 8 truncate, 16 append.
fn __nat_path_open(ptr: Int, n: Int, oflags: Int, rights: Int) -> Int {
  let e0 = __nat_copy_path(ptr, n)
  if e0 != 0 { return e0 }
  var mode = 0
  if (oflags & 16) != 0 { mode = 2 } else if (oflags & 4) != 0 { mode = 3 } else if (oflags & 1) != 0 { mode = 1 }
  if !__nat_trusted() {
    let e1 = __nat_check_path(n)
    if e1 != 0 { return e1 }
  }
  let h = __nat_open(n, mode)
  if h < 0 { return 0 - h }
  let id = __nat_new_slot(h)
  if id < 0 {
    __nat_close_handle(h)
    return 33
  }
  __mem32(12, id)
  return 0
}

// Opens the file at __N_PATH (n bytes) for mode 0 read, 1 write (truncate), 2 append,
// 3 create only; checked unless trusted. The system handle, or minus an error code.
fn __nat_open(n: Int, mode: Int) -> Int {
  if __nat_windows() { return __nat_open_win(mode) }
  return __nat_open_linux(n, mode)
}

fn __nat_open_linux(n: Int, mode: Int) -> Int {
  var flags = 524288                         // O_CLOEXEC
  if mode == 1 { flags = flags | 1 | 64 }    // O_WRONLY | O_CREAT
  if mode == 2 { flags = flags | 1 | 64 }
  if mode == 3 { flags = flags | 1 | 64 | 128 }
  if __nat_trusted() {
    var tf = flags
    if mode == 1 { tf = tf | 512 }           // O_TRUNC
    if mode == 2 { tf = tf | 1024 }          // O_APPEND
    let fd = __s4(257, -100, __mem_addr(__N_PATH), tf, 438)
    if fd < 0 {
      let e = 0 - fd
      return e == 2 ? -44 : e == 13 ? -2 : e == 17 ? -20 : e == 21 ? -31 : -29
    }
    return fd
  }
  let dir = __nat_walk_parent(n)
  if dir < 0 { return dir }
  if __nat_part_is_dot() {
    let _ = __s1(3, dir)
    return -31
  }
  // never through a link at the end, never blocking on a fifo
  let fd = __s4(257, dir, __mem_addr(__N_PART), flags | 131072 | 2048, 438)
  let _ = __s1(3, dir)
  if fd < 0 {
    let e = 0 - fd
    return e == 2 ? -44 : e == 17 ? -20 : e == 40 ? -76 : e == 21 ? -31 : e == 13 ? -2 : -29
  }
  let m = __nat_fstat_mode(fd)
  let links = __load64(__N_TMP + 16)
  if m < 0 || (m & 61440) != 32768 || links != 1 {
    let _ = __s1(3, fd)
    return (m & 61440) == 16384 ? -31 : -76
  }
  // blocking again (F_GETFL / F_SETFL)
  let fl = __s3(72, fd, 3, 0)
  if fl >= 0 { let _ = __s3(72, fd, 4, fl & -2049) }
  if mode == 1 && __s2(77, fd, 0) != 0 {
    let _ = __s1(3, fd)
    return -29
  }
  if mode == 2 && __s3(8, fd, 0, 2) < 0 {
    let _ = __s1(3, fd)
    return -29
  }
  return fd
}

fn __nat_open_win(mode: Int) -> Int {
  if __nat_wide(__N_PATH, __N_W1) == 0 { return -28 }
  var access = -2147483648                    // GENERIC_READ
  if mode != 0 { access = 1073741824 | 65536 } // GENERIC_WRITE | DELETE
  if __nat_trusted() {
    // plain: open or create
    var disp = 3                               // OPEN_EXISTING
    if mode == 1 { disp = 2 }                  // CREATE_ALWAYS
    if mode == 2 { disp = 4 }                  // OPEN_ALWAYS
    if mode == 3 { disp = 1 }                  // CREATE_NEW
    // (no DELETE access here: devices such as NUL refuse it)
    var plain_access = -2147483648
    if mode != 0 { plain_access = 1073741824 }
    let h = __win(__W_CREATEFILE, __mem_addr(__N_W1), plain_access, 7, 0, disp, 128, 0, 0, 0, 0)
    if h == -1 { return 0 - __nat_win_error(__w0(__W_LASTERROR)) }
    if mode == 2 { let _ = __w4(__W_SETPOINTER, h, 0, 0, 2) }
    return h
  }
  if !__nat_win_root() { return -29 }
  let attrs = __w1(__W_GETATTRS, __mem_addr(__N_W1))
  if attrs != 4294967295 && (attrs & 16) != 0 && (attrs & 1024) == 0 { return -31 }
  var h = __win(__W_CREATEFILE, __mem_addr(__N_W1), access, 7, 0, 3, 2097280, 0, 0, 0, 0)
  if mode == 3 && h != -1 {
    let _ = __w1(__W_CLOSEHANDLE, h)
    return -20
  }
  var created = false
  if h == -1 && mode != 0 && __w0(__W_LASTERROR) == 2 {
    h = __win(__W_CREATEFILE, __mem_addr(__N_W1), 1073741824 | 65536, 7, 0, 1, 2097280, 0, 0, 0, 0)
    created = h != -1
  }
  if h == -1 { return 0 - __nat_win_error(__w0(__W_LASTERROR)) }
  let bad = __nat_win_bad(h)
  if bad != 0 {
    if created { let _ = __nat_win_delete(h) }
    let _ = __w1(__W_CLOSEHANDLE, h)
    return 0 - bad
  }
  if mode == 1 && __w1(__W_SETEOF, h) == 0 {
    let _ = __w1(__W_CLOSEHANDLE, h)
    return -29
  }
  if mode == 2 { let _ = __w4(__W_SETPOINTER, h, 0, 0, 2) }
  return h
}

// ---- reading, writing, closing ----------------------------------------------------------

// (fd, iov, iov_count, n_ptr): one buffer; the count done at n_ptr. 0 or an error code.
fn __nat_ffd_read(fd: Int, iov: Int, cnt: Int, nptr: Int) -> Int { return __nat_ffd_io(fd, iov, cnt, nptr, false) }
fn __nat_ffd_write(fd: Int, iov: Int, cnt: Int, nptr: Int) -> Int { return __nat_ffd_io(fd, iov, cnt, nptr, true) }

fn __nat_ffd_io(fd: Int, iov: Int, cnt: Int, nptr: Int, out: Bool) -> Int {
  let s = __nat_fd_slot(fd)
  if s < 0 { return 8 }
  if !out { return __nat_io(__nat_slot_handle(s), iov, cnt, nptr, false) }
  // writes go through the file's buffer, as with the C runtime's files: file_flush
  // hands them on, file_close and file_seek too
  if cnt < 1 {
    __mem32(nptr, 0)
    return 0
  }
  let p = __load32(iov)
  let n = __load32(iov + 4)
  if p + n > 65536 { return 21 }
  let _ = __lock()
  let buf = __nat_fbuf(s)
  var fill = __peek64(__nat_fbuf_len(s))
  if fill + n > __N_FBUF {
    if __nat_fbuf_flush(s) != 0 {
      let _ = __unlock()
      return 29
    }
    fill = 0
  }
  if n >= __N_FBUF {
    // larger than the buffer: written at once
    let _ = __unlock()
    return __nat_io(__nat_slot_handle(s), iov, cnt, nptr, true)
  }
  for i in 0..n { __poke8(buf + fill + i, __load8(p + i)) }
  __poke64(__nat_fbuf_len(s), fill + n)
  let _ = __unlock()
  __mem32(nptr, n)
  return 0
}

// the write buffers of the file slots: 4 KiB each, and how full each is
const __N_FBUF: Int = 4096
fn __nat_fbuf(s: Int) -> Int { return __nat_st() + 524288 + __N_FBUF * s }
fn __nat_fbuf_len(s: Int) -> Int { return __nat_st() + 520192 + 8 * s }

// writes out the buffer of slot s (under the lock): 0, or an error code
fn __nat_fbuf_flush(s: Int) -> Int {
  let fill = __peek64(__nat_fbuf_len(s))
  if fill == 0 { return 0 }
  let h = __nat_slot_handle(s)
  var done = 0
  while done < fill {
    var w = 0
    if __nat_windows() {
      __poke32(__nat_st() + 102528 + 512, 0)
      if __wn(__W_WRITEFILE, h, __nat_fbuf(s) + done, fill - done, __nat_st() + 102528 + 512, 0, 0, 0, 0) == 0 { return 29 }
      w = __peek32(__nat_st() + 102528 + 512)
    } else {
      w = __s3(1, h, __nat_fbuf(s) + done, fill - done)
      if w == -4 { continue }
      if w < 0 { return 29 }
    }
    if w == 0 { return 29 }
    done += w
  }
  __poke64(__nat_fbuf_len(s), 0)
  return 0
}

// one buffer of the iov at `iov` read from or written to system handle h; the count at nptr
fn __nat_io(h: Int, iov: Int, cnt: Int, nptr: Int, out: Bool) -> Int {
  var total = 0
  if cnt > 0 {
    let p = __load32(iov)
    let n = __load32(iov + 4)
    if p + n > 65536 { return 21 }
    if __nat_windows() {
      __mem32(__N_TMP, 0)
      var ok_ = 0
      if out {
        ok_ = __wn(__W_WRITEFILE, h, __mem_addr(p), n, __mem_addr(__N_TMP), 0, 0, 0, 0)
      } else {
        ok_ = __wn(__W_READFILE, h, __mem_addr(p), n, __mem_addr(__N_TMP), 0, 0, 0, 0)
      }
      if ok_ == 0 { return 29 }
      total = __load32(__N_TMP)
    } else {
      var r = 0
      while true {
        r = __s3(out ? 1 : 0, h, __mem_addr(p), n)
        if r != -4 { break }
      }
      if r < 0 { return 29 }
      total = r
    }
  }
  __mem32(nptr, total)
  return 0
}

fn __nat_fd_close(fd: Int) -> Int {
  let _ = __lock()
  let s = __nat_fd_slot(fd)
  if s < 0 {
    let _ = __unlock()
    return 8
  }
  let flushed = __nat_fbuf_flush(s)
  __poke64(__nat_fbuf_len(s), 0)
  let h = __nat_slot_handle(s)
  __poke32(__nat_fds() + 16 * s + 12, 0)
  __poke32(__nat_fds() + 16 * s + 8, (__peek32(__nat_fds() + 16 * s + 8) + 1) & 16777215)
  let _ = __unlock()
  __nat_close_handle(h)
  return flushed == 0 ? 0 : 29
}

fn __nat_append_ok(x: Int) -> Int { return 1 }

// ---- removing, renaming, sizes, directories --------------------------------------------

fn __nat_file_remove(ptr: Int, n: Int) -> Int {
  let e0 = __nat_copy_path(ptr, n)
  if e0 != 0 { return e0 }
  if !__nat_trusted() {
    let e1 = __nat_check_path(n)
    if e1 != 0 { return e1 }
  }
  // opened first under the rules of reading: nothing but such a file can be removed
  let h = __nat_open(n, 0)
  if h < 0 { return 0 - h }
  __nat_close_handle(h)
  if __nat_windows() {
    if __nat_trusted() { return __w1(__W_DELETEFILE, __mem_addr(__N_W1)) != 0 ? 0 : 2 }
    if !__nat_win_root() { return 29 }
    let d = __nat_win_checked(65536)
    if d < 0 { return 0 - d }
    let done = __nat_win_delete(d)
    let _ = __w1(__W_CLOSEHANDLE, d)
    return done ? 0 : 2
  }
  if __nat_trusted() {
    let r = __s3(263, -100, __mem_addr(__N_PATH), 0)
    return r == 0 ? 0 : (r == -13 || r == -1) ? 2 : 29
  }
  let dir = __nat_walk_parent(n)
  if dir < 0 { return 0 - dir }
  let r = __s3(263, dir, __mem_addr(__N_PART), 0)
  let _ = __s1(3, dir)
  return r == 0 ? 0 : (r == -13 || r == -1) ? 2 : 29
}

// op 1 size, 2 rename to the second path, 3 make a directory, 4 remove an empty one,
// 5 seek the open file ptr to byte len, 6 flush it, 7 sync it. A value >= 0 or minus an
// error code.
fn __nat_file_op(op: Int, ptr: Int, n: Int, ptr2: Int, n2: Int) -> Int {
  if op == 5 || op == 6 || op == 7 {
    let s = __nat_fd_slot(ptr)
    if s < 0 { return -28 }
    let _ = __lock()
    let fe = __nat_fbuf_flush(s)
    let _ = __unlock()
    if fe != 0 { return -29 }
    let h = __nat_slot_handle(s)
    if op == 6 { return 0 }
    if op == 7 {
      if __nat_windows() { return __w1(__W_FLUSH, h) != 0 ? 0 : -29 }
      return __s1(74, h) == 0 ? 0 : -29
    }
    if n < 0 { return -28 }
    if __nat_windows() { return __w4(__W_SETPOINTER, h, n, 0, 0) != 0 ? 0 : -29 }
    return __s3(8, h, n, 0) >= 0 ? 0 : -29
  }
  let e0 = __nat_copy_path(ptr, n)
  if e0 != 0 { return 0 - e0 }
  if !__nat_trusted() {
    let e1 = __nat_check_path(n)
    if e1 != 0 { return 0 - e1 }
  }
  if op == 3 || op == 4 { return 0 - __nat_dir_op(n, op == 3) }
  let h = __nat_open(n, 0)
  if h < 0 { return h }
  if op == 1 {
    var size = -29
    if __nat_windows() {
      if __w2(__W_FILESIZE, h, __mem_addr(__N_TMP)) != 0 { size = __load64(__N_TMP) }
    } else {
      if __s2(5, h, __mem_addr(__N_TMP)) == 0 { size = __load64(__N_TMP + 48) }
    }
    __nat_close_handle(h)
    return size
  }
  __nat_close_handle(h)
  if op != 2 { return -28 }
  return __nat_rename(n, ptr2, n2)
}

// Renames the file at __N_PATH (n bytes, checked) to the path at ptr2..ptr2+n2. 0 or minus an error code.
fn __nat_rename(n: Int, ptr2: Int, n2: Int) -> Int {
  // the first path is kept in __N_PART's neighbour while the second is checked
  let first: [Int] = []
  for i in 0..n { push(first, __load8(__N_PATH + i)) }
  let e0 = __nat_copy_path(ptr2, n2)
  if e0 != 0 { return 0 - e0 }
  if !__nat_trusted() {
    let e1 = __nat_check_path(n2)
    if e1 != 0 { return 0 - e1 }
  }
  let second: [Int] = []
  for i in 0..n2 { push(second, __load8(__N_PATH + i)) }
  if __nat_windows() { return __nat_rename_win(first, second) }
  if __nat_trusted() {
    __nat_set_path(first)
    for i in 0..n2 { __mem8(__N_PART + i, second[i]) }
    __mem8(__N_PART + n2, 0)
    let r = __sys(264, -100, __mem_addr(__N_PATH), -100, __mem_addr(__N_PART), 0, 0)
    return r == 0 ? 0 : (r == -13 || r == -1) ? -2 : -29
  }
  // the target must be a file we may write (append: creates it, never truncates)
  let t = __nat_open(n2, 2)
  if t < 0 { return t }
  let _ = __s1(3, t)
  __nat_set_path(first)
  let da = __nat_walk_parent(n)
  if da < 0 { return da }
  let pa: [Int] = []
  var i = 0
  while __load8(__N_PART + i) != 0 {
    push(pa, __load8(__N_PART + i))
    i += 1
  }
  __nat_set_path(second)
  let db = __nat_walk_parent(n2)
  if db < 0 {
    let _ = __s1(3, da)
    return db
  }
  // the first part goes after the second in the scratch area
  let pb = __N_PART + 1100
  for k in 0..len(pa) { __mem8(pb + k, pa[k]) }
  __mem8(pb + len(pa), 0)
  let r = __sys(264, da, __mem_addr(pb), db, __mem_addr(__N_PART), 0, 0)
  let _ = __s1(3, da)
  let _ = __s1(3, db)
  return r == 0 ? 0 : (r == -13 || r == -1) ? -2 : -29
}

fn __nat_set_path(p: [Int]) {
  for i in 0..len(p) { __mem8(__N_PATH + i, p[i]) }
  __mem8(__N_PATH + len(p), 0)
}

fn __nat_rename_win(first: [Int], second: [Int]) -> Int {
  __nat_set_path(second)
  if __nat_wide(__N_PATH, __N_W3) == 0 { return -28 }
  if __nat_trusted() {
    __nat_set_path(first)
    if __nat_wide(__N_PATH, __N_W1) == 0 { return -28 }
    return __w3(__W_MOVEFILE, __mem_addr(__N_W1), __mem_addr(__N_W3), 1) != 0 ? 0 : -2
  }
  if !__nat_win_root() { return -29 }
  // whether the target existed (a file made only for the check is taken away on failure)
  let existed = __w1(__W_GETATTRS, __mem_addr(__N_W3)) != 4294967295
  let t = __nat_open_win(2)
  if t < 0 { return t }
  let _ = __w1(__W_CLOSEHANDLE, t)
  // (the check above used __N_W3 for the handle's final path: make the target's name again)
  __nat_set_path(second)
  if __nat_wide(__N_PATH, __N_W3) == 0 { return -28 }
  // the full name of the target, as "\\?\..." for the rename
  let to = __N_TMP + 64
  let fl = __w4(__W_FULLPATH, __mem_addr(__N_W3), 1080, __mem_addr(__N_W1), 0)
  if fl <= 0 || fl >= 1000 {
    if !existed { __nat_win_drop_empty_at(second) }
    return -28
  }
  // FILE_RENAME_INFO: flags (replace), root 0, length, name
  let unc = __load8(__N_W1) == '\\' && __load8(__N_W1 + 2) == '\\'
  let pre = unc ? "\\\\?\\UNC" : "\\\\?\\"
  var w = 20
  for i in 0..len(pre) {
    __mem8(to + w, pre[i])
    __mem8(to + w + 1, 0)
    w += 2
  }
  let from_i = unc ? 1 : 0
  for i in from_i..fl {
    __mem8(to + w, __load8(__N_W1 + 2 * i))
    __mem8(to + w + 1, __load8(__N_W1 + 2 * i + 1))
    w += 2
  }
  __mem8(to + w, 0)
  __mem8(to + w + 1, 0)
  __mem64(to, 1)
  __mem64(to + 8, 0)
  __mem32(to + 16, w - 20)
  // the source, checked, renamed through its handle
  __nat_set_path(first)
  if __nat_wide(__N_PATH, __N_W1) == 0 { return -28 }
  let h = __nat_win_checked(65536 | 1048576)
  if h < 0 {
    if !existed { __nat_win_drop_empty_at(second) }
    return h
  }
  if __w4(__W_SETFILEINFO, h, 3, __mem_addr(to), w + 6) == 0 {
    let _ = __w1(__W_CLOSEHANDLE, h)
    if !existed { __nat_win_drop_empty_at(second) }
    return -2
  }
  if !__nat_win_inside(h, false) {
    let _ = __w1(__W_CLOSEHANDLE, h)
    return -76
  }
  let _ = __w1(__W_CLOSEHANDLE, h)
  return 0
}

// takes away an empty file that a failed rename left at path p
fn __nat_win_drop_empty_at(p: [Int]) {
  __nat_set_path(p)
  if __nat_wide(__N_PATH, __N_W1) == 0 { return }
  let h = __nat_win_checked(65536 | 128)
  if h < 0 { return }
  if __w2(__W_FILESIZE, h, __mem_addr(__N_TMP + 900)) != 0 && __load64(__N_TMP + 900) == 0 { let _ = __nat_win_delete(h) }
  let _ = __w1(__W_CLOSEHANDLE, h)
}

// Makes (make) or removes an empty directory at __N_PATH (n bytes). 0 or an error code.
fn __nat_dir_op(n: Int, make: Bool) -> Int {
  if __nat_windows() {
    if __nat_wide(__N_PATH, __N_W1) == 0 { return 28 }
    if __nat_trusted() {
      if make {
        if __w2(__W_MKDIR, __mem_addr(__N_W1), 0) != 0 { return 0 }
        let e = __w0(__W_LASTERROR)
        return e == 183 ? 20 : e == 3 ? 44 : 2
      }
      if __w1(__W_RMDIR, __mem_addr(__N_W1)) != 0 { return 0 }
      let e = __w0(__W_LASTERROR)
      return e == 145 ? 55 : (e == 2 || e == 3) ? 44 : 2
    }
    if !__nat_win_root() { return 29 }
    var created = false
    if make {
      if __w2(__W_MKDIR, __mem_addr(__N_W1), 0) == 0 {
        let e = __w0(__W_LASTERROR)
        return e == 183 ? 20 : e == 3 ? 44 : 2
      }
      created = true
    }
    let h = __win(__W_CREATEFILE, __mem_addr(__N_W1), 0, 7, 0, 3, 35651584, 0, 0, 0, 0)
    if h == -1 {
      let e = __w0(__W_LASTERROR)
      return (e == 2 || e == 3) ? 44 : 2
    }
    for i in 0..52 { __mem8(__N_TMP + i, 0) }
    let info = __w2(__W_GETFILEINFO, h, __mem_addr(__N_TMP)) != 0
    let attrs = __load32(__N_TMP)
    let inside = info && (attrs & 16) != 0 && (attrs & 1024) == 0 && __nat_win_inside(h, false)
    let _ = __w1(__W_CLOSEHANDLE, h)
    if !inside {
      if created { let _ = __w1(__W_RMDIR, __mem_addr(__N_W1)) }
      return ((attrs & 16) != 0 || created) ? 76 : 54
    }
    if make { return 0 }
    if __w1(__W_RMDIR, __mem_addr(__N_W1)) == 0 {
      let e = __w0(__W_LASTERROR)
      return e == 145 ? 55 : e == 5 ? 2 : 29
    }
    return 0
  }
  if __nat_trusted() {
    if make {
      let r = __s3(258, -100, __mem_addr(__N_PATH), 511)
      return r == 0 ? 0 : r == -17 ? 20 : r == -2 ? 44 : r == -13 ? 2 : 29
    }
    let r = __s3(263, -100, __mem_addr(__N_PATH), 512)
    return r == 0 ? 0 : (r == -39 || r == -17) ? 55 : r == -2 ? 44 : r == -13 ? 2 : 29
  }
  let dir = __nat_walk_parent(n)
  if dir < 0 { return 0 - dir }
  if __nat_part_is_dot() {
    let _ = __s1(3, dir)
    return 28
  }
  if make {
    let r = __s3(258, dir, __mem_addr(__N_PART), 511)
    let _ = __s1(3, dir)
    return r == 0 ? 0 : r == -17 ? 20 : r == -2 ? 44 : r == -13 ? 2 : 29
  }
  let r = __s3(263, dir, __mem_addr(__N_PART), 512)
  let _ = __s1(3, dir)
  return r == 0 ? 0 : (r == -39 || r == -17) ? 55 : r == -2 ? 44 : r == -20 ? 54 : r == -13 ? 2 : 29
}

// ---- directory listings ----------------------------------------------------------------

// Entry `index` of the directory at ptr..ptr+len copied to dst: its length, -1 after
// the last, or minus an error code. The listing is read at index 0 and kept.
fn __nat_dir_entry(ptr: Int, n: Int, index: Int, dst: Int) -> Int {
  if index == 0 {
    if n <= 0 || n >= 1020 { return -28 }
    let e0 = __nat_copy_path(ptr, n)
    if e0 != 0 { return 0 - e0 }
    if !__nat_trusted() {
      let e1 = __nat_check_path(n)
      if e1 != 0 { return 0 - e1 }
    }
    __mem32(__N_DIR, 0)
    __mem32(__N_DIR + 4, 0)
    let r = __nat_windows() ? __nat_list_win(n) : __nat_list_linux(n)
    if r != 0 { return 0 - r }
  }
  if index < 0 || index >= __load32(__N_DIR) { return -1 }
  var p = __N_DIR + 8
  for _ in 0..index {
    while __load8(p) != 0 { p += 1 }
    p += 1
  }
  var len_ = 0
  while __load8(p + len_) != 0 { len_ += 1 }
  if dst < 0 || dst + len_ > 65536 { return -28 }
  for i in 0..len_ { __mem8(dst + i, __load8(p + i)) }
  return len_
}

// adds a name (from addr, n bytes; a directory gets "/") to the kept listing. false if full.
fn __nat_dir_add(addr: Int, n: Int, is_dir: Bool) -> Bool {
  if n == 1 && __load8(addr) == '.' { return true }
  if n == 2 && __load8(addr) == '.' && __load8(addr + 1) == '.' { return true }
  let used = __load32(__N_DIR + 4)
  if used + n + 2 > __N_DIR_CAP { return false }
  let at = __N_DIR + 8 + used
  for i in 0..n { __mem8(at + i, __load8(addr + i)) }
  var k = n
  if is_dir {
    __mem8(at + k, '/')
    k += 1
  }
  __mem8(at + k, 0)
  __mem32(__N_DIR + 4, used + k + 1)
  __mem32(__N_DIR, __load32(__N_DIR) + 1)
  return true
}

fn __nat_list_linux(n: Int) -> Int {
  var dfd = -1
  if __nat_trusted() {
    dfd = __s4(257, -100, __mem_addr(__N_PATH), 589824, 0)
    if dfd < 0 { return dfd == -13 ? 2 : 44 }
  } else {
    let pfd = __nat_walk_parent(n)
    if pfd < 0 { return 0 - pfd }
    if __nat_part_is_dot() {
      dfd = pfd
    } else {
      dfd = __s4(257, pfd, __mem_addr(__N_PART), 720896, 0)
      if dfd < 0 {
        let is_link = __s4(262, pfd, __mem_addr(__N_PART), __mem_addr(__N_TMP), 256) == 0 && (__load32(__N_TMP + 24) & 61440) == 40960
        let _ = __s1(3, pfd)
        return (is_link || dfd == -40) ? 76 : dfd == -13 ? 2 : 44
      }
      let _ = __s1(3, pfd)
    }
  }
  // getdents64 into a buffer after the kept listing's area is not possible: use __N_TMP.. as a small buffer
  let buf = __N_W1
  while true {
    let got = __s3(217, dfd, __mem_addr(buf), 4096)
    if got < 0 {
      let _ = __s1(3, dfd)
      return 29
    }
    if got == 0 { break }
    var off = 0
    while off < got {
      let reclen = __load8(buf + off + 16) | (__load8(buf + off + 17) << 8)
      let typ = __load8(buf + off + 18)
      let name = buf + off + 19
      var nl = 0
      while __load8(name + nl) != 0 { nl += 1 }
      var is_dir = typ == 4
      if typ == 0 {
        // the file system did not say: ask, without following a link
        is_dir = __s4(262, dfd, __mem_addr(name), __mem_addr(__N_TMP), 256) == 0 && (__load32(__N_TMP + 24) & 61440) == 16384
      }
      if !__nat_dir_add(name, nl, is_dir) {
        let _ = __s1(3, dfd)
        return 29
      }
      off += reclen
    }
  }
  let _ = __s1(3, dfd)
  return 0
}

fn __nat_list_win(n: Int) -> Int {
  if __nat_wide(__N_PATH, __N_W1) == 0 { return 28 }
  let attr = __w1(__W_GETATTRS, __mem_addr(__N_W1))
  if attr == 4294967295 || (attr & 16) == 0 { return 44 }
  if !__nat_trusted() {
    if (attr & 1024) != 0 { return 76 }
    if !__nat_win_root() { return 29 }
    let t = __win(__W_CREATEFILE, __mem_addr(__N_W1), 0, 7, 0, 3, 33554432, 0, 0, 0, 0)
    if t == -1 { return 44 }
    let inside = __nat_win_inside(t, true)
    let _ = __w1(__W_CLOSEHANDLE, t)
    if !inside { return 76 }
  }
  // "path/*"
  __mem8(__N_PATH + n, '/')
  __mem8(__N_PATH + n + 1, '*')
  __mem8(__N_PATH + n + 2, 0)
  if __nat_wide(__N_PATH, __N_W1) == 0 { return 28 }
  let fd = __N_W3                         // WIN32_FIND_DATAW (592 bytes)
  let h = __win(__W_FINDFIRST, __mem_addr(__N_W1), __mem_addr(fd), 0, 0, 0, 0, 0, 0, 0, 0)
  if h == -1 { return __w0(__W_LASTERROR) == 2 ? 0 : 44 }
  let name = __N_TMP
  while true {
    let nb = __wn(__W_TOUTF8, 65001, 0, __mem_addr(fd + 44), -1, __mem_addr(name), 1000, 0, 0)
    if nb > 1 {
      if !__nat_dir_add(name, nb - 1, (__load32(fd) & 16) != 0) {
        let _ = __w1(__W_FINDCLOSE, h)
        return 29
      }
    }
    if __w2(__W_FINDNEXT, h, __mem_addr(fd)) == 0 { break }
  }
  let _ = __w1(__W_FINDCLOSE, h)
  return 0
}

// ---- environment, time, memory ---------------------------------------------------------

// The value of an environment variable copied to dst (at most cap bytes): its length,
// or -1 if it is not set or does not fit.
fn __nat_env_get(ptr: Int, n: Int, dst: Int, cap: Int) -> Int {
  if n <= 0 || n >= 256 || ptr < 0 || ptr + n > 65536 { return -1 }
  if cap < 0 || cap > 65536 || dst < 0 || dst + cap > 65536 { return -1 }
  for i in 0..n {
    let c = __load8(ptr + i)
    if c == 0 || c == '=' { return -1 }
  }
  if __nat_windows() {
    for i in 0..n { __mem8(__N_PATH + i, __load8(ptr + i)) }
    __mem8(__N_PATH + n, 0)
    if __wn(__W_TOWIDE, 65001, 8, __mem_addr(__N_PATH), -1, __mem_addr(__N_W1), 300, 0, 0) <= 0 { return -1 }
    // the value in UTF-16 goes to __N_W2.. (up to 8000 units here)
    let _ = __w1(__W_SETLASTERROR, 0)
    let got = __w3(__W_GETENV, __mem_addr(__N_W1), __mem_addr(__N_W2), 8000)
    if got == 0 { return __w0(__W_LASTERROR) == 203 ? -1 : 0 }
    if got >= 8000 { return -1 }
    let out = __wn(__W_TOUTF8, 65001, 0, __mem_addr(__N_W2), got, __mem_addr(dst), cap, 0, 0)
    return out > 0 ? out : -1
  }
  // Linux: the environment follows the arguments on the initial stack
  let block = __argv_block()
  let argc = __peek64(block)
  var p = block + 8 * (argc + 2)
  while true {
    let s = __peek64(p)
    if s == 0 { return -1 }
    var match_ = true
    for i in 0..n {
      if match_ && __peek8(s + i) != __load8(ptr + i) { match_ = false }
    }
    if match_ && __peek8(s + n) == '=' {
      var len_ = 0
      while __peek8(s + n + 1 + len_) != 0 { len_ += 1 }
      if len_ > cap { return -1 }
      for i in 0..len_ { __mem8(dst + i, __peek8(s + n + 1 + i)) }
      return len_
    }
    p += 8
  }
  return -1
}

fn __nat_sleep(ms: Int) -> Int {
  if ms <= 0 { return 0 }
  let t = min(ms, 3600000)
  if __nat_windows() {
    let _ = __w1(__W_SLEEP, t)
    return 0
  }
  __mem64(__N_TMP, t / 1000)
  __mem64(__N_TMP + 8, (t % 1000) * 1000000)
  while __s2(35, __mem_addr(__N_TMP), __mem_addr(__N_TMP)) == -4 { }
  return 0
}

// 0: bytes in use, 1: the peak of that, 2: the id of this process
fn __nat_mem_stat(which: Int) -> Int {
  if which == 2 { return __nat_windows() ? __w0(__W_PID) : __s1(39, 0) }
  return __heap_bytes()
}

// ---- other programs ------------------------------------------------------------------
// The same contract as the C runtime's ink_proc_*: results >= 0 ok, -1 not allowed,
// -2 cannot start, -3 failed, -4 timed out, -6 too many open files, -7 invalid argument.

// An environment variable as a string (none if it is not set).
fn __nat_getenv(name: Str) -> Str? {
  if !__nat_windows() {
    // the environment follows the arguments on the initial stack
    let block = __argv_block()
    var p = block + 8 * (__peek64(block) + 2)
    while true {
      let s = __peek64(p)
      if s == 0 { return none }
      var same = true
      for i in 0..len(name) {
        if same && __peek8(s + i) != name[i] { same = false }
      }
      if same && __peek8(s + len(name)) == '=' {
        let b: [Int] = []
        var k = s + len(name) + 1
        while __peek8(k) != 0 {
          push(b, __peek8(k))
          k += 1
        }
        return some(from_bytes(b))
      }
      p += 8
    }
  }
  for i in 0..len(name) { __mem8(__N_TMP + 900 + i, name[i]) }
  // the value lands in the scratch area after the kept listing's key
  let got = __nat_env_get(__N_TMP + 900, len(name), __N_W3, 2000)
  if got < 0 { return none }
  let s = __str_new(got)
  for k in 0..got { __str_set(s, k, __load8(__N_W3 + k)) }
  return some(s)
}

fn __nat_proc_allowed(program: Str) -> Bool {
  if __nat_trusted() { return true }
  match __nat_getenv("INK_ALLOW_PROC") {
    none { return true }
    some(list) {
      for entry in split(list, ",") {
        if entry == "*" || entry == program { return true }
      }
      return false
    }
  }
}

// A slot (4..63) for a system handle, without a generation: the files of proc_run.
fn __nat_raw_slot(h: Int) -> Int {
  let _ = __lock()
  var s = 4
  while s < 64 && __nat_slot_used(s) { s += 1 }
  if s == 64 {
    let _ = __unlock()
    return -1
  }
  __poke64(__nat_fds() + 16 * s, h)
  __poke32(__nat_fds() + 16 * s + 12, 1)
  let _ = __unlock()
  return s
}

fn __nat_raw_free(s: Int) {
  __nat_close_handle(__nat_slot_handle(s))
  __poke32(__nat_fds() + 16 * s + 12, 0)
  __poke32(__nat_fds() + 16 * s + 8, (__peek32(__nat_fds() + 16 * s + 8) + 1) & 16777215)
}

fn __nat_raw_ok(s: Int) -> Bool { return s >= 4 && s < 64 && __nat_slot_used(s) }

// An empty temporary file, open for reading and writing, that disappears when it is
// closed (and that a started program inherits). Its system handle, or -1.
fn __nat_temp() -> Int {
  if __nat_windows() {
    let n = __w2(__W_TEMPPATH, 1000, __mem_addr(__N_W1))
    if n == 0 || n > 1000 - 14 { return -1 }
    // the prefix "ink"
    __mem8(__N_TMP + 960, 'i')
    __mem8(__N_TMP + 961, 0)
    __mem8(__N_TMP + 962, 'n')
    __mem8(__N_TMP + 963, 0)
    __mem8(__N_TMP + 964, 'k')
    __mem8(__N_TMP + 965, 0)
    __mem8(__N_TMP + 966, 0)
    __mem8(__N_TMP + 967, 0)
    if __w4(__W_TEMPNAME, __mem_addr(__N_W1), __mem_addr(__N_TMP + 960), 0, __mem_addr(__N_W3)) == 0 { return -1 }
    // SECURITY_ATTRIBUTES (length, descriptor, inherit): inheritable
    let sa = __N_PROC + 896
    __mem32(sa, 24)
    __mem32(sa + 4, 0)
    __mem64(sa + 8, 0)
    __mem32(sa + 16, 1)
    __mem32(sa + 20, 0)
    let h = __win(__W_CREATEFILE, __mem_addr(__N_W3), -1073741824, 7, __mem_addr(sa), 2, 67109120, 0, 0, 0, 0)
    if h == -1 {
      let _ = __w1(__W_DELETEFILE, __mem_addr(__N_W3))
      return -1
    }
    return h
  }
  var dir = "/tmp"
  match __nat_getenv("TMPDIR") {
    some(d) {
      if len(d) > 0 && len(d) < 900 { dir = d }
    }
    none { }
  }
  for i in 0..len(dir) { __mem8(__N_PATH + i, dir[i]) }
  __mem8(__N_PATH + len(dir), 0)
  // an unnamed file (O_TMPFILE | O_RDWR | O_CLOEXEC)
  let fd = __s4(257, -100, __mem_addr(__N_PATH), 4784130, 384)
  if fd >= 0 { return fd }
  // where the file system has no unnamed files: a new name, removed at once
  for attempt in 0..16 {
    let name = dir + "/ink-proc-" + to_hex(__nat_now_ms() * 7919 + attempt * 104729 + __s1(39, 0))
    for i in 0..len(name) { __mem8(__N_PATH + i, name[i]) }
    __mem8(__N_PATH + len(name), 0)
    let f = __s4(257, -100, __mem_addr(__N_PATH), 524482, 384)
    if f >= 0 {
      let _ = __s3(263, -100, __mem_addr(__N_PATH), 0)
      return f
    }
  }
  return -1
}

// monotonic milliseconds (Linux)
fn __nat_now_ms() -> Int {
  let _ = __s2(228, 1, __mem_addr(__N_PROC + 960))
  return __load64(__N_PROC + 960) * 1000 + __load64(__N_PROC + 968) / 1000000
}

fn __nat_seek0(h: Int) -> Bool {
  if __nat_windows() { return __w4(__W_SETPOINTER, h, 0, 0, 0) != 0 }
  return __s3(8, h, 0, 0) == 0
}

// A temporary file for the input of the next proc_run: its slot.
fn __nat_proc_open(unused: Int) -> Int {
  let h = __nat_temp()
  if h < 0 { return -3 }
  let s = __nat_raw_slot(h)
  if s < 0 {
    __nat_close_handle(h)
    return -6
  }
  return s
}

fn __nat_pfd_read(fd: Int, iov: Int, cnt: Int, nptr: Int) -> Int {
  if !__nat_raw_ok(fd) { return 8 }
  return __nat_io(__nat_slot_handle(fd), iov, cnt, nptr, false)
}

fn __nat_pfd_write(fd: Int, iov: Int, cnt: Int, nptr: Int) -> Int {
  if !__nat_raw_ok(fd) { return 8 }
  return __nat_io(__nat_slot_handle(fd), iov, cnt, nptr, true)
}

fn __nat_pfd_close(fd: Int) -> Int {
  if !__nat_raw_ok(fd) { return 8 }
  __nat_raw_free(fd)
  return 0
}

// background programs: slot s at __nat_bg(s), 48 bytes:
// used (4: 1 running or done, 2 being set up), finished (4), out (4), err (4), status (8),
// process (8: pid or handle), job (8), generation (4)
fn __nat_bg(s: Int) -> Int { return __nat_st() + 458752 + 48 * s }

// Runs the program whose zero-terminated arguments (the program first) are at
// ptr..ptr+n, for at most timeout_ms (-1: in the background). in_fd > 0: input from that
// temporary file (closed here), output captured: the result is out + 64 * err. in_fd 0:
// shares this program's input and output. The exit status goes to memory[16].
fn __nat_proc_run(ptr: Int, n: Int, in_fd: Int, timeout_ms: Int) -> Int {
  let bg = timeout_ms == -1
  var in_h = -1
  if in_fd != 0 {
    if !__nat_raw_ok(in_fd) { return -7 }
    in_h = __nat_slot_handle(in_fd)
    // the slot is free again; the handle is closed at the end
    __poke32(__nat_fds() + 16 * in_fd + 12, 0)
  }
  var out_s = -1
  var err_s = -1
  var slot = -1
  var status = 0
  let result = __nat_proc_run2(ptr, n, in_h, timeout_ms, bg)
  // __nat_proc_run2 leaves the slots it took at memory 36880 .. 36892
  out_s = __load32(36880) - 1
  err_s = __load32(36884) - 1
  slot = __load32(36888) - 1
  status = __load64(36896)
  if in_h >= 0 { __nat_close_handle(in_h) }
  if slot >= 0 && __peek32(__nat_bg(slot)) == 2 { __poke32(__nat_bg(slot), 0) }
  if result < 0 {
    if out_s >= 0 { __nat_raw_free(out_s) }
    if err_s >= 0 { __nat_raw_free(err_s) }
  } else if !bg {
    __mem64(16, status)
  }
  return result
}

fn __nat_proc_run2(ptr: Int, n: Int, in_h: Int, timeout_ms: Int, bg: Bool) -> Int {
  __mem32(36880, 0)
  __mem32(36884, 0)
  __mem32(36888, 0)
  __mem64(36896, 0)
  if n <= 0 || n > 32768 || ptr < 0 || ptr + n > 65536 || __load8(ptr + n - 1) != 0 { return -7 }
  if (timeout_ms < 1 && !bg) || (bg && in_h < 0) { return -7 }
  var slot = -1
  if bg {
    let _ = __lock()
    for k in 0..16 {
      if slot < 0 && __peek32(__nat_bg(k)) == 0 { slot = k }
    }
    if slot < 0 {
      let _ = __unlock()
      return -6
    }
    __poke32(__nat_bg(slot), 2)
    let _ = __unlock()
    __mem32(36888, slot + 1)
  }
  // the arguments
  let args: [Str] = []
  var p = 0
  while p < n {
    if len(args) == 1024 { return -7 }
    var e = p
    while __load8(ptr + e) != 0 { e += 1 }
    let s = __str_new(e - p)
    for k in 0..e - p { __str_set(s, k, __load8(ptr + p + k)) }
    push(args, s)
    p = e + 1
  }
  if len(args[0]) == 0 { return -7 }
  if !__nat_proc_allowed(args[0]) { return -1 }
  let wait = min(timeout_ms, 3600000)
  var out_h = -1
  var err_h = -1
  if in_h >= 0 {
    out_h = __nat_temp()
    if out_h < 0 { return -3 }
    let os_ = __nat_raw_slot(out_h)
    if os_ < 0 {
      __nat_close_handle(out_h)
      return -6
    }
    __mem32(36880, os_ + 1)
    err_h = __nat_temp()
    if err_h < 0 { return -3 }
    let es = __nat_raw_slot(err_h)
    if es < 0 {
      __nat_close_handle(err_h)
      return -6
    }
    __mem32(36884, es + 1)
    if !__nat_seek0(in_h) { return -3 }
  }
  var r = 0
  if __nat_windows() { r = __nat_spawn_win(args, in_h, out_h, err_h, wait, bg, slot) } else { r = __nat_spawn_linux(args, in_h, out_h, err_h, wait, bg, slot) }
  if r < 0 || bg { return r }
  if in_h >= 0 {
    if !__nat_seek0(out_h) || !__nat_seek0(err_h) { return -3 }
    return (__load32(36880) - 1) + 64 * (__load32(36884) - 1)
  }
  return 0
}

// a zero-terminated copy of s (to give its address to the system)
fn __nat_cstr(s: Str) -> Str {
  let c = __str_new(len(s) + 1)
  for i in 0..len(s) { __str_set(c, i, s[i]) }
  __str_set(c, len(s), 0)
  return c
}

fn __nat_put64(buf: Str, at: Int, v: Int) {
  for k in 0..8 { __str_set(buf, at + k, (v >> (8 * k)) & 255) }
}

fn __nat_spawn_linux(args: [Str], in_h: Int, out_h: Int, err_h: Int, wait: Int, bg: Bool, slot: Int) -> Int {
  // argv: pointers to zero-terminated copies (kept alive in `cs`)
  let cs: [Str] = []
  for x in args { push(cs, __nat_cstr(x)) }
  let argv = __str_new(8 * (len(cs) + 1))
  for i in 0..len(cs) { __nat_put64(argv, 8 * i, __str_addr(cs[i])) }
  __nat_put64(argv, 8 * len(cs), 0)
  // the environment of this program
  let block = __argv_block()
  let envp = block + 8 * (__peek64(block) + 1)
  // where to look for the program: as given if it has a '/', else each directory of PATH
  let tries: [Str] = []
  if find(args[0], "/", 0) >= 0 {
    push(tries, cs[0])
  } else {
    let path = __nat_getenv("PATH") ?? "/usr/local/bin:/usr/bin:/bin"
    for d in split(path, ":") {
      let dir = len(d) == 0 ? "." : d
      push(tries, __nat_cstr(dir + "/" + args[0]))
    }
  }
  // a pipe that tells whether exec failed (both ends close on exec)
  if __s2(293, __mem_addr(__N_PROC), 524288) != 0 { return -3 }
  let ep0 = __load32(__N_PROC)
  let ep1 = __load32(__N_PROC + 4)
  let pid = __s1(57, 0)
  if pid < 0 {
    let _ = __s1(3, ep0)
    let _ = __s1(3, ep1)
    return -2
  }
  if pid == 0 {
    // the child: standard handles, its own process group, nothing else open, exec
    if in_h >= 0 {
      let _ = __s2(33, in_h, 0)
      let _ = __s2(33, out_h, 1)
      let _ = __s2(33, err_h, 2)
      let _ = __s2(109, 0, 0)
    }
    for fd in 3..256 {
      if fd != ep1 { let _ = __s1(3, fd) }
    }
    var e = 2
    for t in tries {
      let r = __s3(59, __str_addr(t), __str_addr(argv), envp)
      if r != -2 && r != -13 && r != -20 { e = 0 - r }
      if r == -13 && e == 2 { e = 13 }
    }
    __mem32(__N_PROC + 8, e)
    let _ = __s3(1, ep1, __mem_addr(__N_PROC + 8), 4)
    let _ = __s1(60, 127)
  }
  if in_h >= 0 { let _ = __s2(109, pid, pid) }
  let _ = __s1(3, ep1)
  var got = -4
  while got == -4 { got = __s3(0, ep0, __mem_addr(__N_PROC + 8), 4) }
  let _ = __s1(3, ep0)
  if got > 0 {
    let _ = __s4(61, pid, __mem_addr(__N_PROC + 16), 0, 0)
    return -2
  }
  if bg {
    let b = __nat_bg(slot)
    __poke32(b + 4, 0)
    __poke32(b + 8, __load32(36880))
    __poke32(b + 12, __load32(36884))
    __poke64(b + 24, pid)
    __poke64(b + 32, 0)
    let gen = (__peek32(b + 40) + 1) % 1000000
    __poke32(b + 40, gen)
    __poke32(b, 1)
    return 100000 + slot + gen * 16
  }
  let deadline = __nat_now_ms() + wait
  var step = 200000
  while true {
    let r = __s4(61, pid, __mem_addr(__N_PROC + 16), 1, 0)
    if r == pid {
      __mem64(36896, __nat_wstatus(__load32(__N_PROC + 16)))
      return 0
    }
    if r < 0 && r != -4 { return -3 }
    if __nat_now_ms() >= deadline {
      let _ = __s2(62, in_h >= 0 ? 0 - pid : pid, 9)
      while __s4(61, pid, __mem_addr(__N_PROC + 16), 0, 0) == -4 { }
      return -4
    }
    __mem64(__N_PROC + 32, 0)
    __mem64(__N_PROC + 40, step)
    let _ = __s2(35, __mem_addr(__N_PROC + 32), 0)
    if step < 10000000 { step *= 2 }
  }
  return -3
}

// the exit status in a wait status: the code, or 128 + the signal
fn __nat_wstatus(st: Int) -> Int {
  if (st & 127) == 0 { return (st >> 8) & 255 }
  return 128 + (st & 127)
}

// Windows: refuses batch files (cmd.exe would read their arguments again) and names
// whose last character Windows drops
fn __nat_is_batch(name: Str) -> Bool {
  let n = len(name)
  if n > 0 && (name[n - 1] == '.' || name[n - 1] == ' ') { return true }
  if n < 4 { return false }
  let ext = to_lower(substr(name, n - 4, n))
  return ext == ".bat" || ext == ".cmd"
}

// One argument quoted the way CommandLineToArgvW and the C runtime split a command line.
fn __nat_quote(arg: Str) -> Str {
  var plain = len(arg) > 0
  for i in 0..len(arg) {
    let c = arg[i]
    if c == ' ' || c == '\t' || c == '\n' || c == 11 || c == '"' { plain = false }
  }
  if plain { return arg }
  let out: [Int] = ['"']
  var i = 0
  while true {
    var slashes = 0
    while i < len(arg) && arg[i] == '\\' {
      slashes += 1
      i += 1
    }
    if i >= len(arg) {
      for _ in 0..2 * slashes { push(out, '\\') }
      break
    }
    if arg[i] == '"' {
      for _ in 0..2 * slashes + 1 { push(out, '\\') }
    } else {
      for _ in 0..slashes { push(out, '\\') }
    }
    push(out, arg[i])
    i += 1
  }
  push(out, '"')
  return from_bytes(out)
}

fn __nat_spawn_win(args: [Str], in_h: Int, out_h: Int, err_h: Int, wait: Int, bg: Bool, slot: Int) -> Int {
  if __nat_is_batch(args[0]) { return -7 }
  let parts: [Str] = []
  for x in args { push(parts, __nat_quote(x)) }
  let line = __nat_cstr(join(parts, " "))
  // the command line in UTF-16
  let cmd = __str_new(2 * 32768 + 16)
  let wn = __wn(__W_TOWIDE, 65001, 8, __str_addr(line), -1, __str_addr(cmd), 32767, 0, 0)
  if wn <= 0 { return -7 }
  // STARTUPINFOEXW (112 bytes) at __N_PROC, PROCESS_INFORMATION at +128, handle list at +160
  let si = __N_PROC
  for i in 0..112 { __mem8(si + i, 0) }
  __mem32(si, 112)
  __mem32(si + 60, 256)                  // STARTF_USESTDHANDLES
  var h0 = in_h
  var h1 = out_h
  var h2 = err_h
  if in_h < 0 {
    h0 = __win(__W_STDHANDLE, -10, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    h1 = __win(__W_STDHANDLE, -11, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    h2 = __win(__W_STDHANDLE, -12, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    let _ = __w3(__W_SETHANDLEINFO, h0, 1, 1)
    let _ = __w3(__W_SETHANDLEINFO, h1, 1, 1)
    let _ = __w3(__W_SETHANDLEINFO, h2, 1, 1)
  }
  __mem64(si + 80, h0)
  __mem64(si + 88, h1)
  __mem64(si + 96, h2)
  // only these handles are handed on (not this program's sockets or other files)
  var nlist = 0
  for h in [h0, h1, h2] {
    var seen = h == 0 || h == -1
    for q in 0..nlist {
      if __load64(__N_PROC + 160 + 8 * q) == h { seen = true }
    }
    if !seen {
      __mem64(__N_PROC + 160 + 8 * nlist, h)
      nlist += 1
    }
  }
  let pi = __N_PROC + 128
  var made = false
  if nlist > 0 {
    __mem64(__N_PROC + 200, 0)
    let _ = __w4(__W_INITATTRS, 0, 1, 0, __mem_addr(__N_PROC + 200))
    let size = __load64(__N_PROC + 200)
    if size > 0 && size < 4096 {
      let attrs = __str_new(size + 16)
      if __w4(__W_INITATTRS, __str_addr(attrs), 1, 0, __mem_addr(__N_PROC + 200)) != 0 {
        if __wn(__W_UPDATEATTR, __str_addr(attrs), 0, 131074, __mem_addr(__N_PROC + 160), nlist * 8, 0, 0, 0) != 0 {
          __mem64(si + 104, __str_addr(attrs))
          made = (__win(__W_CREATEPROCESS, 0, __str_addr(cmd), 0, 0, 1, 524292, 0, 0, __mem_addr(si), __mem_addr(pi)) & 4294967295) != 0
        }
        let _ = __w1(__W_DELETEATTRS, __str_addr(attrs))
      }
    }
  }
  if !made {
    // where the list cannot be used (handles of an old console): the plain way
    __mem32(si, 104)
    __mem64(si + 104, 0)
    if (__win(__W_CREATEPROCESS, 0, __str_addr(cmd), 0, 0, 1, 4, 0, 0, __mem_addr(si), __mem_addr(pi)) & 4294967295) == 0 { return -2 }
  }
  let hp = __load64(pi)
  let ht = __load64(pi + 8)
  // a job, so that stopping it also stops what it started
  var job = __win(__W_CREATEJOB, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
  if job != 0 && __w2(__W_ASSIGNJOB, job, hp) == 0 {
    let _ = __w1(__W_CLOSEHANDLE, job)
    job = 0
  }
  let _ = __w1(__W_RESUME, ht)
  let _ = __w1(__W_CLOSEHANDLE, ht)
  if bg {
    let b = __nat_bg(slot)
    __poke32(b + 4, 0)
    __poke32(b + 8, __load32(36880))
    __poke32(b + 12, __load32(36884))
    __poke64(b + 24, hp)
    __poke64(b + 32, job)
    let gen = (__peek32(b + 40) + 1) % 1000000
    __poke32(b + 40, gen)
    __poke32(b, 1)
    return 100000 + slot + gen * 16
  }
  var result = 0
  if __w2(__W_WAIT, hp, wait) != 0 {
    if job != 0 { let _ = __w2(__W_TERMINATEJOB, job, 1) }
    let _ = __w2(__W_TERMINATE, hp, 1)
    let _ = __w2(__W_WAIT, hp, 5000)
    result = -4
  } else {
    __mem32(__N_PROC + 216, 0)
    let _ = __w2(__W_EXITCODE, hp, __mem_addr(__N_PROC + 216))
    __mem64(36896, __load32(__N_PROC + 216))
  }
  let _ = __w1(__W_CLOSEHANDLE, hp)
  if job != 0 { let _ = __w1(__W_CLOSEHANDLE, job) }
  return result
}

// A program started in the background. mode 0: wait up to timeout_ms, stop it if it has
// not ended, give its output like proc_run (or -4). mode 1: 1 if it still runs, 0 if it
// has ended. mode 2: stop it and forget it. mode 3: wait up to timeout_ms; 1 or 0 as mode 1.
fn __nat_proc_wait(id: Int, timeout_ms: Int, mode: Int) -> Int {
  let rel = id - 100000
  if id < 100000 || rel / 16 >= 1000000 { return -7 }
  let s = rel % 16
  let b = __nat_bg(s)
  if __peek32(b) != 1 || __peek32(b + 40) != rel / 16 { return -7 }
  var wait = max(min(timeout_ms, 3600000), 0)
  if mode == 1 || mode == 2 { wait = 0 }
  let proc_ = __peek64(b + 24)
  if __peek32(b + 4) == 0 {
    if __nat_windows() {
      if __w2(__W_WAIT, proc_, wait) == 0 {
        __mem32(__N_PROC + 216, 0)
        let _ = __w2(__W_EXITCODE, proc_, __mem_addr(__N_PROC + 216))
        __poke64(b + 16, __load32(__N_PROC + 216))
        __poke32(b + 4, 1)
      }
    } else {
      let deadline = __nat_now_ms() + wait
      var step = 200000
      while true {
        let r = __s4(61, proc_, __mem_addr(__N_PROC + 16), 1, 0)
        if r == proc_ {
          __poke64(b + 16, __nat_wstatus(__load32(__N_PROC + 16)))
          __poke32(b + 4, 1)
          break
        }
        if r < 0 && r != -4 {
          __poke64(b + 16, 127)
          __poke32(b + 4, 1)
          break
        }
        if __nat_now_ms() >= deadline { break }
        __mem64(__N_PROC + 32, 0)
        __mem64(__N_PROC + 40, step)
        let _ = __s2(35, __mem_addr(__N_PROC + 32), 0)
        if step < 10000000 { step *= 2 }
      }
    }
  }
  if mode == 1 || mode == 3 { return __peek32(b + 4) != 0 ? 0 : 1 }
  var timed_out = false
  if __peek32(b + 4) == 0 {
    timed_out = true
    if __nat_windows() {
      let job = __peek64(b + 32)
      if job != 0 { let _ = __w2(__W_TERMINATEJOB, job, 1) }
      let _ = __w2(__W_TERMINATE, proc_, 1)
      let _ = __w2(__W_WAIT, proc_, 5000)
    } else {
      let _ = __s2(62, 0 - proc_, 9)
      while __s4(61, proc_, __mem_addr(__N_PROC + 16), 0, 0) == -4 { }
    }
  }
  if __nat_windows() {
    let _ = __w1(__W_CLOSEHANDLE, proc_)
    let job = __peek64(b + 32)
    if job != 0 { let _ = __w1(__W_CLOSEHANDLE, job) }
  }
  let ofd = __peek32(b + 8) - 1
  let efd = __peek32(b + 12) - 1
  __poke32(b, 0)
  let have = ofd >= 0 && efd >= 0 && __nat_raw_ok(ofd) && __nat_raw_ok(efd)
  if mode == 2 || timed_out || !have || !__nat_seek0(__nat_slot_handle(ofd)) || !__nat_seek0(__nat_slot_handle(efd)) {
    if ofd >= 0 && __nat_raw_ok(ofd) { __nat_raw_free(ofd) }
    if efd >= 0 && __nat_raw_ok(efd) { __nat_raw_free(efd) }
    return mode == 2 ? 0 : timed_out ? -4 : -3
  }
  __mem64(16, __peek64(b + 16))
  return ofd + 64 * efd
}

// ---- sockets ---------------------------------------------------------------------------
// The C runtime's contract (ink_net_*): connection ids slot | generation << 8, listener ids
// with bit 60 too; results >= 0 ok, -1 not allowed, -2 cannot resolve, -3 failed,
// -4 timed out, -5 not an open connection, -6 too many, -7 invalid argument, -8 the name
// resolves to a local address, -9 cannot listen there.
// Tables live in the runtime's region (__state_addr):
//   +0      250 connections of 24 bytes: socket, generation, in use
//   +6144   8 listeners of 24 bytes
//   +6400   Windows: whether sockets are started
//   +8192   poll entries (258 of 16 bytes)
//   +16384  DNS query, +17408 DNS answer (4 KiB), +32768 a file being read (64 KiB)
//   +102400 a socket address (128 bytes), +102528 scratch

const __N_MAXCONN: Int = 250
const __N_LISTEN_TAG: Int = 1152921504606846976

fn __nat_st() -> Int { return __state_addr() }

fn __nat_conn(s: Int) -> Int { return __nat_st() + 24 * s }
fn __nat_lst(s: Int) -> Int { return __nat_st() + 6144 + 24 * s }

fn __nat_net_now() -> Int {
  if __nat_windows() { return __win(61, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0) }
  return __nat_now_ms()
}

fn __nat_net_init() -> Bool {
  if !__nat_windows() { return true }
  let st = __nat_st()
  if __peek64(st + 6400) == 1 { return true }
  // WSAStartup(2.2, data)
  if __w2(43, 514, st + 102528) != 0 { return false }
  __poke64(st + 6400, 1)
  return true
}

fn __nat_net_close_sock(s: Int) {
  if __nat_windows() { let _ = __w1(48, s) } else { let _ = __s1(3, s) }
}

// the system error of the last socket call on Windows
fn __nat_wsa_error() -> Int { return __w0(60) }

// the slot of an open connection id, or -1
fn __nat_net_slot(id: Int) -> Int {
  let s = id & 255
  if id < 0 || (id & __N_LISTEN_TAG) != 0 || s >= __N_MAXCONN { return -1 }
  let c = __nat_conn(s)
  if __peek64(c + 16) == 0 || __peek64(c + 8) != (id >> 8) { return -1 }
  return s
}

fn __nat_listen_slot(id: Int) -> Int {
  if id < 0 || (id & __N_LISTEN_TAG) == 0 { return -1 }
  let plain = id - __N_LISTEN_TAG
  let s = plain & 255
  if s >= 8 { return -1 }
  let l = __nat_lst(s)
  if __peek64(l + 16) == 0 || __peek64(l + 8) != (plain >> 8) { return -1 }
  return s
}

// a new connection id for socket sock, or -6
fn __nat_net_add(sock: Int) -> Int {
  for s in 0..__N_MAXCONN {
    let c = __nat_conn(s)
    if __peek64(c + 16) == 0 {
      let gen = (__peek64(c + 8) + 1) & 281474976710655
      __poke64(c, sock)
      __poke64(c + 8, gen)
      __poke64(c + 16, 1)
      return s | (gen << 8)
    }
  }
  return -6
}

fn __nat_net_nonblocking(sock: Int) {
  if __nat_windows() {
    __poke32(__nat_st() + 102528, 1)
    let _ = __w3(49, sock, -2147195266, __nat_st() + 102528)
  } else {
    let fl = __s3(72, sock, 3, 0)
    if fl >= 0 { let _ = __s3(72, sock, 4, fl | 2048) }
  }
}

// 1 ready, 0 timed out, -1 error (for reading, or for writing with `out`)
fn __nat_net_wait(sock: Int, out: Bool, timeout_ms: Int) -> Int {
  let t = max(min(timeout_ms, 600000), 0)
  let p = __nat_st() + 8192
  if __nat_windows() {
    __poke64(p, sock)
    __poke32(p + 8, out ? 16 : 768)
    let n = __w3(57, p, 1, t)
    if n == 4294967295 { return -1 }
    return n == 0 ? 0 : 1
  }
  __poke32(p, sock)
  __poke32(p + 4, out ? 4 : 1)
  let start = __nat_net_now()
  var left = t
  while true {
    let n = __s3(7, p, 1, left)
    if n >= 0 { return n == 0 ? 0 : 1 }
    if n != -4 { return -1 }
    left = t - (__nat_net_now() - start)
    if left <= 0 { return 0 }
  }
  return 0
}

// the host name at ptr..ptr+n as a string, or none (empty, too long, a zero byte inside)
fn __nat_host(ptr: Int, n: Int) -> Str? {
  if n < 1 || n > 255 || ptr < 0 || ptr + n > 65536 { return none }
  let b: [Int] = []
  for i in 0..n {
    let c = __load8(ptr + i)
    if c == 0 { return none }
    push(b, c)
  }
  return some(from_bytes(b))
}

fn __nat_lower(s: Str) -> Str { return to_lower(s) }

// whether host:port is in the comma separated list of environment variable `var` (or no list)
fn __nat_net_allowed(var_: Str, host: Str, port: Int) -> Bool {
  match __nat_getenv(var_) {
    none { return true }
    some(list) {
      for e in split(list, ",") {
        let colon = find_last(e, ":")
        if colon > 0 && colon < len(e) - 1 {
          let digits = substr(e, colon + 1, len(e))
          let leading_zero = len(digits) > 1 && digits[0] == '0'
          if !leading_zero {
            match parse_int(digits) {
              some(p) {
                var all_digits = true
                for i in 0..len(digits) {
                  if !is_digit(digits[i]) { all_digits = false }
                }
                if all_digits && p == port && __nat_lower(substr(e, 0, colon)) == __nat_lower(host) { return true }
              }
              none { }
            }
          }
        }
      }
      return false
    }
  }
}

// An IP address literal: 4 or 16 bytes, or none.
fn __nat_ip(text: Str) -> [Int]? {
  let v4 = __nat_ip4(text)
  if is_some(v4) { return v4 }
  return __nat_ip6(text)
}

fn __nat_ip4(text: Str) -> [Int]? {
  let parts = split(text, ".")
  if len(parts) != 4 { return none }
  let out: [Int] = []
  for p in parts {
    if len(p) == 0 || len(p) > 3 { return none }
    for i in 0..len(p) {
      if !is_digit(p[i]) { return none }
    }
    if len(p) > 1 && p[0] == '0' { return none }
    let v = parse_int(p) ?? 999
    if v > 255 { return none }
    push(out, v)
  }
  return some(out)
}

fn __nat_ip6(text: Str) -> [Int]? {
  if len(text) < 2 || find(text, ":", 0) < 0 { return none }
  // an embedded IPv4 address at the end
  var t = text
  let tail: [Int] = []
  let last = find_last(t, ":")
  if find(substr(t, last + 1, len(t)), ".", 0) >= 0 {
    match __nat_ip4(substr(t, last + 1, len(t))) {
      some(v4) {
        for b in v4 { push(tail, b) }
        t = substr(t, 0, last + 1) + "0:0"
      }
      none { return none }
    }
  }
  let halves = split(t, "::")
  if len(halves) > 2 { return none }
  let head: [Int] = []
  let back: [Int] = []
  for k in 0..len(halves) {
    let h = halves[k]
    if len(h) == 0 { continue }
    for g in split(h, ":") {
      if len(g) == 0 || len(g) > 4 { return none }
      var v = 0
      for i in 0..len(g) {
        let c = g[i]
        var d = -1
        if c >= '0' && c <= '9' { d = c - '0' }
        if c >= 'a' && c <= 'f' { d = c - 'a' + 10 }
        if c >= 'A' && c <= 'F' { d = c - 'A' + 10 }
        if d < 0 { return none }
        v = v * 16 + d
      }
      if k == 0 { push(head, v) } else { push(back, v) }
    }
  }
  let groups = len(head) + len(back)
  if len(halves) == 1 && groups != 8 { return none }
  if len(halves) == 2 && groups > 7 { return none }
  let all_: [Int] = []
  for v in head { push(all_, v) }
  for _ in 0..8 - groups { push(all_, 0) }
  for v in back { push(all_, v) }
  let out: [Int] = []
  for v in all_ {
    push(out, v >> 8)
    push(out, v & 255)
  }
  if len(tail) == 4 {
    for i in 0..4 { out[12 + i] = tail[i] }
  }
  return some(out)
}

// not a public unicast IPv4 address (host byte order)
fn __nat_local4(a: Int) -> Bool {
  return (a >> 24) == 0 || (a >> 24) == 10 || (a >> 24) == 127 || (a >> 22) == 401 || (a >> 16) == 43518
    || (a >> 20) == 2753 || (a >> 8) == 12582912 || (a >> 8) == 12582914 || (a >> 8) == 12605539
    || (a >> 16) == 49320 || (a >> 17) == 25353 || (a >> 8) == 13054820 || (a >> 8) == 13303921 || (a >> 28) >= 14
}

fn __nat_v4at(b: [Int], i: Int) -> Int { return (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3] }

// not a public address (the rules of the C runtime's ink_net_local)
fn __nat_local(b: [Int]) -> Bool {
  if len(b) == 4 { return __nat_local4(__nat_v4at(b, 0)) }
  var z8 = true
  for i in 0..8 {
    if b[i] != 0 { z8 = false }
  }
  let z10 = z8 && b[8] == 0 && b[9] == 0
  if z10 && b[10] == 255 && b[11] == 255 { return __nat_local4(__nat_v4at(b, 12)) }
  if z10 && b[10] == 0 && b[11] == 0 { return true }
  if z8 && b[8] == 255 && b[9] == 255 && b[10] == 0 && b[11] == 0 { return __nat_local4(__nat_v4at(b, 12)) }
  if b[0] == 0 && b[1] == 100 && b[2] == 255 && b[3] == 155 {
    var wk = true
    for i in 4..12 {
      if b[i] != 0 { wk = false }
    }
    if wk { return __nat_local4(__nat_v4at(b, 12)) }
    if b[4] == 0 && b[5] == 1 { return true }
  }
  if b[0] == 32 && b[1] == 2 { return __nat_local4(__nat_v4at(b, 2)) }
  if b[0] == 32 && b[1] == 1 && b[2] == 0 && b[3] == 0 { return true }
  if b[0] == 32 && b[1] == 1 && b[2] == 13 && b[3] == 184 { return true }
  if b[0] == 1 && b[1] == 0 && !z8 {
    var d = true
    for i in 2..8 {
      if b[i] != 0 { d = false }
    }
    if d { return true }
  }
  if (b[0] & 254) == 252 { return true }
  if b[0] == 254 && (b[1] & 128) != 0 { return true }
  if b[0] == 255 { return true }
  return false
}

// A socket address for ip (4 or 16 bytes) and port at memory address p; its length.
fn __nat_sockaddr(p: Int, ip: [Int], port: Int) -> Int {
  for i in 0..28 { __poke8(p + i, 0) }
  if len(ip) == 4 {
    __poke8(p, 2)
    __poke8(p + 2, port >> 8)
    __poke8(p + 3, port & 255)
    for i in 0..4 { __poke8(p + 4 + i, ip[i]) }
    return 16
  }
  __poke8(p, __nat_windows() ? 23 : 10)
  __poke8(p + 2, port >> 8)
  __poke8(p + 3, port & 255)
  for i in 0..16 { __poke8(p + 8 + i, ip[i]) }
  return 28
}

// The addresses of a host name: IPv4 first, then IPv6 (each 4 or 16 bytes).
fn __nat_resolve(host: Str, timeout_ms: Int) -> [[Int]] {
  let out: [[Int]] = []
  if __nat_windows() {
    // getaddrinfo(host, NULL, hints: stream sockets) -> a list of ADDRINFOA
    let st = __nat_st()
    let h = __nat_cstr(host)
    for i in 0..48 { __poke8(st + 102528 + i, 0) }
    __poke32(st + 102528 + 8, 1)
    __poke64(st + 102600, 0)
    if __w4(58, __str_addr(h), 0, st + 102528, st + 102600) != 0 { return out }
    var ai = __peek64(st + 102600)
    let v6: [[Int]] = []
    while ai != 0 {
      let fam = __peek32(ai + 4)
      let sa = __peek64(ai + 32)
      if fam == 2 && sa != 0 {
        let b: [Int] = []
        for i in 0..4 { push(b, __peek8(sa + 4 + i)) }
        push(out, b)
      } else if fam == 23 && sa != 0 {
        let b: [Int] = []
        for i in 0..16 { push(b, __peek8(sa + 8 + i)) }
        push(v6, b)
      }
      ai = __peek64(ai + 40)
    }
    let _ = __w1(59, __peek64(st + 102600))
    for b in v6 { push(out, b) }
    return out
  }
  // Linux: /etc/hosts, then the name servers of /etc/resolv.conf
  let lname = __nat_lower(host)
  let v6: [[Int]] = []
  for line in lines(__nat_read_sys("/etc/hosts")) {
    let hash = find(line, "#", 0)
    let l = hash >= 0 ? substr(line, 0, hash) : line
    let ws = words(l)
    if len(ws) >= 2 {
      var named = false
      for i in 1..len(ws) {
        if __nat_lower(ws[i]) == lname { named = true }
      }
      if named {
        match __nat_ip(ws[0]) {
          some(b) {
            if len(b) == 4 { push(out, b) } else { push(v6, b) }
          }
          none { }
        }
      }
    }
  }
  if len(out) + len(v6) == 0 && lname == "localhost" {
    push(out, [127, 0, 0, 1])
    push(v6, [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])
  }
  if len(out) + len(v6) == 0 {
    let servers: [[Int]] = []
    for line in lines(__nat_read_sys("/etc/resolv.conf")) {
      let ws = words(line)
      if len(ws) >= 2 && ws[0] == "nameserver" {
        match __nat_ip(ws[1]) {
          some(b) { push(servers, b) }
          none { }
        }
      }
    }
    if len(servers) == 0 { push(servers, [127, 0, 0, 1]) }
    let start = __nat_net_now()
    for server in servers {
      if len(out) + len(v6) == 0 {
        let left = min(timeout_ms - (__nat_net_now() - start), 5000)
        if left > 0 {
          for b in __nat_dns(server, host, 1, left) { push(out, b) }
          let left2 = min(timeout_ms - (__nat_net_now() - start), 5000)
          if left2 > 0 {
            for b in __nat_dns(server, host, 28, left2) { push(v6, b) }
          }
        }
      }
    }
  }
  for b in v6 { push(out, b) }
  return out
}

// A system file read whole, outside the program's file sandbox (Linux; "" if it cannot be read).
fn __nat_read_sys(path: Str) -> Str {
  let p = __nat_cstr(path)
  let fd = __s4(257, -100, __str_addr(p), 524288, 0)
  if fd < 0 { return "" }
  let buf = __nat_st() + 32768
  let got = __s3(0, fd, buf, 65536)
  let _ = __s1(3, fd)
  if got <= 0 { return "" }
  let s = __str_new(got)
  for i in 0..got { __str_set(s, i, __peek8(buf + i)) }
  return s
}

// One DNS question (type 1 A or 28 AAAA) for name to server over UDP: the addresses.
fn __nat_dns(server: [Int], name: Str, qtype: Int, timeout_ms: Int) -> [[Int]] {
  let out: [[Int]] = []
  let st = __nat_st()
  let q = st + 16384
  let id = (__nat_net_now() * 2654435761 + qtype) & 65535
  let bytes_: [Int] = [id >> 8, id & 255, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0]
  for label in split(name, ".") {
    if len(label) == 0 || len(label) > 63 { return out }
    push(bytes_, len(label))
    for i in 0..len(label) { push(bytes_, label[i]) }
  }
  push(bytes_, 0)
  push(bytes_, qtype >> 8)
  push(bytes_, qtype & 255)
  push(bytes_, 0)
  push(bytes_, 1)
  for i in 0..len(bytes_) { __poke8(q + i, bytes_[i]) }
  // SOCK_DGRAM | SOCK_CLOEXEC
  let fam = len(server) == 4 ? 2 : 10
  let sock = __s3(41, fam, 524290, 0)
  if sock < 0 { return out }
  let sa = st + 102400
  let sl = __nat_sockaddr(sa, server, 53)
  if __s3(42, sock, sa, sl) != 0 {
    let _ = __s1(3, sock)
    return out
  }
  let _ = __sys(44, sock, q, len(bytes_), 0, 0, 0)
  let ans = st + 17408
  let start = __nat_net_now()
  var got = -1
  while got < 0 {
    let left = timeout_ms - (__nat_net_now() - start)
    if left <= 0 || __nat_net_wait(sock, false, left) != 1 { break }
    let n = __sys(45, sock, ans, 4096, 0, 0, 0)
    if n >= 12 && __peek8(ans) == (id >> 8) && __peek8(ans + 1) == (id & 255) { got = n }
  }
  let _ = __s1(3, sock)
  if got < 12 || (__peek8(ans + 3) & 15) != 0 { return out }
  let qd = (__peek8(ans + 4) << 8) | __peek8(ans + 5)
  let an = (__peek8(ans + 6) << 8) | __peek8(ans + 7)
  var p = 12
  for _ in 0..qd {
    p = __nat_dns_skip(ans, p, got)
    p += 4
  }
  for _ in 0..an {
    p = __nat_dns_skip(ans, p, got)
    if p + 10 > got { return out }
    let typ = (__peek8(ans + p) << 8) | __peek8(ans + p + 1)
    let rdlen = (__peek8(ans + p + 8) << 8) | __peek8(ans + p + 9)
    p += 10
    if p + rdlen > got { return out }
    if (typ == 1 && rdlen == 4) || (typ == 28 && rdlen == 16) {
      let b: [Int] = []
      for i in 0..rdlen { push(b, __peek8(ans + p + i)) }
      push(out, b)
    }
    p += rdlen
  }
  return out
}

// past a (possibly compressed) name in a DNS message
fn __nat_dns_skip(m: Int, at: Int, n: Int) -> Int {
  var p = at
  while p < n {
    let l = __peek8(m + p)
    if l == 0 { return p + 1 }
    if (l & 192) == 192 { return p + 2 }
    p += l + 1
  }
  return n
}

fn __nat_net_connect(ptr: Int, n: Int, port: Int, timeout_ms: Int) -> Int {
  if port < 1 || port > 65535 || timeout_ms < 1 { return -7 }
  let host = __nat_host(ptr, n) ?? ""
  if len(host) == 0 { return -7 }
  if !__nat_trusted() && !__nat_net_allowed("INK_ALLOW_NET", host, port) { return -1 }
  if !__nat_net_init() { return -3 }
  var free_ = false
  for s in 0..__N_MAXCONN {
    if __peek64(__nat_conn(s) + 16) == 0 { free_ = true }
  }
  if !free_ { return -6 }
  // an IP literal is used as written; only a name is resolved
  var addrs: [[Int]] = []
  var literal = false
  match __nat_ip(host) {
    some(b) {
      push(addrs, b)
      literal = true
    }
    none { addrs = __nat_resolve(host, timeout_ms) }
  }
  if len(addrs) == 0 { return -2 }
  let start = __nat_net_now()
  var result = -3
  for b in addrs {
    let left = timeout_ms - (__nat_net_now() - start)
    if !literal && __nat_lower(host) != "localhost" && __nat_local(b) {
      result = -8
      continue
    }
    if left <= 0 {
      result = -4
      break
    }
    var fam = 2
    if len(b) == 16 { fam = __nat_windows() ? 23 : 10 }
    var sock = -1
    if __nat_windows() {
      sock = __win(44, fam, 1, 6, 0, 0, 0, 0, 0, 0, 0)
      if sock == -1 { continue }
    } else {
      sock = __s3(41, fam, 526337, 0)
      if sock < 0 { continue }
    }
    __nat_net_nonblocking(sock)
    let sa = __nat_st() + 102400
    let sl = __nat_sockaddr(sa, b, port)
    var r = 0
    if __nat_windows() { r = __w3(45, sock, sa, sl) } else { r = __s3(42, sock, sa, sl) }
    if r != 0 {
      var pending = false
      if __nat_windows() { pending = r == 4294967295 && __nat_wsa_error() == 10035 } else { pending = r == -115 }
      var ready = -1
      if pending { ready = __nat_net_connected(sock, left) }
      if ready != 1 {
        __nat_net_close_sock(sock)
        result = ready == 0 ? -4 : -3
        continue
      }
    }
    result = __nat_net_add(sock)
    if result < 0 { __nat_net_close_sock(sock) }
    break
  }
  return result
}

// waits for a connect to finish: 1 connected, 0 time is over, -1 failed
fn __nat_net_connected(sock: Int, timeout_ms: Int) -> Int {
  let t = max(min(timeout_ms, 600000), 0)
  if __nat_windows() {
    // success shows in the write set, failure in the error set (select with two fd_sets)
    let st = __nat_st()
    let w = st + 102528
    let e = st + 102528 + 16
    let tv = st + 102528 + 32
    __poke32(w, 1)
    __poke64(w + 8, sock)
    __poke32(e, 1)
    __poke64(e + 8, sock)
    __poke32(tv, t / 1000)
    __poke32(tv + 4, (t % 1000) * 1000)
    let n = __win(50, 0, 0, w, e, tv, 0, 0, 0, 0, 0) & 4294967295
    if n == 4294967295 { return -1 }
    if n == 0 { return 0 }
    return __peek32(e) != 0 ? -1 : 1
  }
  let ready = __nat_net_wait(sock, true, t)
  if ready != 1 { return ready }
  // SO_ERROR
  let st = __nat_st()
  __poke32(st + 102528, 0)
  __poke32(st + 102532, 4)
  if __sys(55, sock, 1, 4, st + 102528, st + 102532, 0) != 0 || __peek32(st + 102528) != 0 { return -1 }
  return 1
}

fn __nat_net_send(id: Int, ptr: Int, n: Int, timeout_ms: Int) -> Int {
  let s = __nat_net_slot(id)
  if s < 0 { return -5 }
  if n < 1 || n > 65536 || timeout_ms < 0 || ptr < 0 || ptr + n > 65536 { return -7 }
  let sock = __peek64(__nat_conn(s))
  let start = __nat_net_now()
  if timeout_ms == 0 {
    __mem64(16, 0)
    let r = __nat_net_send1(sock, ptr, n)
    if r >= 0 { return r }
    return r == -100 ? 0 : -3
  }
  var result = -3
  while true {
    let left = timeout_ms - (__nat_net_now() - start)
    if left <= 0 {
      result = -4
      break
    }
    let ready = __nat_net_wait(sock, true, left)
    if ready != 1 {
      result = ready == 0 ? -4 : -3
      break
    }
    let r = __nat_net_send1(sock, ptr, n)
    if r > 0 {
      result = r
      break
    }
    if r == -100 { continue }
    break
  }
  __mem64(16, __nat_net_now() - start)
  return result
}

// one send: the count, -100 if it would block, or -3
fn __nat_net_send1(sock: Int, ptr: Int, n: Int) -> Int {
  if __nat_windows() {
    let r = __w4(46, sock, __mem_addr(ptr), n, 0)
    if r != 4294967295 { return r }
    return __nat_wsa_error() == 10035 ? -100 : -3
  }
  // MSG_NOSIGNAL: a closed peer gives an error, not a signal
  let r = __sys(44, sock, __mem_addr(ptr), n, 16384, 0, 0)
  if r >= 0 { return r }
  return (r == -11 || r == -4) ? -100 : -3
}

fn __nat_net_recv(id: Int, ptr: Int, max_: Int, timeout_ms: Int) -> Int {
  let s = __nat_net_slot(id)
  if s < 0 { return -5 }
  if max_ < 1 || max_ > 65536 || timeout_ms < 1 || ptr < 0 || ptr + max_ > 65536 { return -7 }
  let sock = __peek64(__nat_conn(s))
  let start = __nat_net_now()
  while true {
    let left = timeout_ms - (__nat_net_now() - start)
    if left <= 0 { return -4 }
    let ready = __nat_net_wait(sock, false, left)
    if ready != 1 { return ready == 0 ? -4 : -3 }
    if __nat_windows() {
      let r = __w4(47, sock, __mem_addr(ptr), max_, 0)
      if r != 4294967295 { return r }
      if __nat_wsa_error() != 10035 { return -3 }
    } else {
      let r = __sys(45, sock, __mem_addr(ptr), max_, 0, 0, 0)
      if r >= 0 { return r }
      if r != -11 && r != -4 { return -3 }
    }
  }
  return -3
}

fn __nat_net_close(id: Int) -> Int {
  let s = __nat_net_slot(id)
  if s < 0 { return -5 }
  __nat_net_close_sock(__peek64(__nat_conn(s)))
  __poke64(__nat_conn(s) + 16, 0)
  return 0
}

// the text of an address: "a.b.c.d:port" or "[v6]:port"
fn __nat_addr_text(b: [Int], port: Int) -> Str {
  if len(b) == 4 { return Str(b[0]) + "." + Str(b[1]) + "." + Str(b[2]) + "." + Str(b[3]) + ":" + Str(port) }
  let g: [Int] = []
  for i in 0..8 { push(g, (b[2 * i] << 8) | b[2 * i + 1]) }
  // the longest run of at least two zero groups becomes "::"
  var best = -1
  var best_len = 0
  var i = 0
  while i < 8 {
    if g[i] == 0 {
      var j = i
      while j < 8 && g[j] == 0 { j += 1 }
      if j - i > best_len && j - i >= 2 {
        best = i
        best_len = j - i
      }
      i = j
    } else {
      i += 1
    }
  }
  let parts: [Str] = []
  var k = 0
  var text = ""
  while k < 8 {
    if k == best {
      text = text + "::"
      k += best_len
      continue
    }
    if len(text) > 0 && !ends_with(text, ":") { text = text + ":" }
    text = text + to_lower(to_hex(g[k]))
    k += 1
  }
  if len(parts) > 0 { text = join(parts, ":") }
  return "[" + text + "]:" + Str(port)
}

// the address of a socket address at p (family, port, bytes)
fn __nat_sockaddr_read(p: Int) -> ([Int], Int) {
  let fam = __peek8(p) | (__peek8(p + 1) << 8)
  let port = (__peek8(p + 2) << 8) | __peek8(p + 3)
  let b: [Int] = []
  if fam == 2 {
    for i in 0..4 { push(b, __peek8(p + 4 + i)) }
  } else {
    for i in 0..16 { push(b, __peek8(p + 8 + i)) }
  }
  return (b, port)
}

fn __nat_net_peer(id: Int, ptr: Int) -> Int {
  let s = __nat_net_slot(id)
  if s < 0 { return -5 }
  if ptr < 0 || ptr + 80 > 65536 { return -7 }
  let sock = __peek64(__nat_conn(s))
  let sa = __nat_st() + 102400
  __poke32(sa + 128, 128)
  var r = 0
  if __nat_windows() { r = __w3(56, sock, sa, sa + 128) } else { r = __s3(52, sock, sa, sa + 128) }
  if r != 0 { return -3 }
  let (b, port) = __nat_sockaddr_read(sa)
  let t = __nat_addr_text(b, port)
  if len(t) >= 80 { return -3 }
  for i in 0..len(t) { __mem8(ptr + i, t[i]) }
  return len(t)
}

fn __nat_net_listen(ptr: Int, n: Int, port: Int) -> Int {
  if port < 0 || port > 65535 { return -7 }
  let host = __nat_host(ptr, n) ?? ""
  if len(host) == 0 { return -7 }
  if !__nat_trusted() && !__nat_net_allowed("INK_ALLOW_LISTEN", host, port) { return -1 }
  if !__nat_net_init() { return -3 }
  var slot = -1
  for k in 0..8 {
    if slot < 0 && __peek64(__nat_lst(k) + 16) == 0 { slot = k }
  }
  if slot < 0 { return -6 }
  // only IP addresses
  let b = __nat_ip(host) ?? []
  if len(b) == 0 { return -7 }
  var fam = 2
  if len(b) == 16 { fam = __nat_windows() ? 23 : 10 }
  let st = __nat_st()
  var sock = -1
  if __nat_windows() {
    sock = __win(44, fam, 1, 6, 0, 0, 0, 0, 0, 0, 0)
    if sock == -1 { return -3 }
    // SO_EXCLUSIVEADDRUSE: no other program takes over the port
    __poke32(st + 102528, 1)
    let _ = __win(51, sock, 65535, -5, st + 102528, 4, 0, 0, 0, 0, 0)
    if len(b) == 16 { let _ = __win(51, sock, 41, 27, st + 102528, 4, 0, 0, 0, 0, 0) }
  } else {
    sock = __s3(41, fam, 524289, 0)
    if sock < 0 { return -3 }
    __poke32(st + 102528, 1)
    let _ = __sys(54, sock, 1, 2, st + 102528, 4, 0)
    if len(b) == 16 { let _ = __sys(54, sock, 41, 26, st + 102528, 4, 0) }
  }
  let sa = st + 102400
  let sl = __nat_sockaddr(sa, b, port)
  var ok_ = false
  if __nat_windows() { ok_ = __w3(52, sock, sa, sl) == 0 && __w2(53, sock, 128) == 0 } else { ok_ = __s3(49, sock, sa, sl) == 0 && __s2(50, sock, 128) == 0 }
  if !ok_ {
    __nat_net_close_sock(sock)
    return -9
  }
  __nat_net_nonblocking(sock)
  let l = __nat_lst(slot)
  let gen = (__peek64(l + 8) + 1) & 281474976710655
  __poke64(l, sock)
  __poke64(l + 8, gen)
  __poke64(l + 16, 1)
  return __N_LISTEN_TAG | slot | (gen << 8)
}

fn __nat_net_accept(id: Int, timeout_ms: Int) -> Int {
  let ls = __nat_listen_slot(id)
  if ls < 0 { return -5 }
  if timeout_ms < 1 { return -7 }
  let lsock = __peek64(__nat_lst(ls))
  let start = __nat_net_now()
  while true {
    let left = timeout_ms - (__nat_net_now() - start)
    if left <= 0 { return -4 }
    let ready = __nat_net_wait(lsock, false, left)
    if ready != 1 { return ready == 0 ? -4 : -3 }
    var sock = -1
    if __nat_windows() {
      sock = __win(54, lsock, 0, 0, 0, 0, 0, 0, 0, 0, 0)
      if sock == -1 {
        let e = __nat_wsa_error()
        if e == 10035 || e == 10054 { continue }
        return -3
      }
    } else {
      // accept4 with SOCK_CLOEXEC
      sock = __s4(288, lsock, 0, 0, 524288)
      if sock < 0 {
        if sock == -11 || sock == -4 || sock == -103 || sock == -71 { continue }
        return -3
      }
    }
    __nat_net_nonblocking(sock)
    let r = __nat_net_add(sock)
    if r < 0 { __nat_net_close_sock(sock) }
    return r
  }
  return -3
}

fn __nat_net_port(id: Int) -> Int {
  let ls = __nat_listen_slot(id)
  if ls < 0 { return -5 }
  let sa = __nat_st() + 102400
  __poke32(sa + 128, 128)
  var r = 0
  if __nat_windows() { r = __w3(55, __peek64(__nat_lst(ls)), sa, sa + 128) } else { r = __s3(51, __peek64(__nat_lst(ls)), sa, sa + 128) }
  if r != 0 { return -3 }
  return (__peek8(sa + 2) << 8) | __peek8(sa + 3)
}

fn __nat_net_unlisten(id: Int) -> Int {
  let ls = __nat_listen_slot(id)
  if ls < 0 { return -5 }
  __nat_net_close_sock(__peek64(__nat_lst(ls)))
  __poke64(__nat_lst(ls) + 16, 0)
  return 0
}

// n ids (int64) at ptr, one result byte each after them: 1 = readable. The number ready.
fn __nat_net_poll(ptr: Int, n: Int, timeout_ms: Int) -> Int {
  if n < 0 || n > __N_MAXCONN + 8 || timeout_ms < 1 || ptr < 0 || ptr + n * 9 > 65536 { return -7 }
  let t = min(timeout_ms, 600000)
  if n == 0 {
    let _ = __nat_sleep(t)
    return 0
  }
  let p = __nat_st() + 8192
  let size = __nat_windows() ? 16 : 8
  for i in 0..n {
    let id = __load64(ptr + 8 * i)
    var sock = -1
    if id >= 0 && (id & __N_LISTEN_TAG) != 0 {
      let ls = __nat_listen_slot(id)
      if ls < 0 { return -5 }
      sock = __peek64(__nat_lst(ls))
    } else {
      let s = __nat_net_slot(id)
      if s < 0 { return -5 }
      sock = __peek64(__nat_conn(s))
    }
    let e = p + size * i
    for k in 0..size { __poke8(e + k, 0) }
    if __nat_windows() {
      __poke64(e, sock)
      __poke32(e + 8, 768)
    } else {
      __poke32(e, sock)
      __poke32(e + 4, 1)
    }
  }
  var count = 0
  if __nat_windows() {
    count = __w3(57, p, n, t)
    if count == 4294967295 { return -3 }
  } else {
    let start = __nat_net_now()
    var left = t
    while true {
      count = __s3(7, p, n, left)
      if count >= 0 { break }
      if count != -4 { return -3 }
      left = t - (__nat_net_now() - start)
      if left <= 0 {
        count = 0
        break
      }
    }
  }
  var ready = 0
  for i in 0..n {
    var rev = 0
    var hit = false
    if __nat_windows() {
      rev = __peek8(p + 16 * i + 10) | (__peek8(p + 16 * i + 11) << 8)
      hit = (rev & 771) != 0
    } else {
      rev = __peek8(p + 8 * i + 6) | (__peek8(p + 8 * i + 7) << 8)
      hit = (rev & 25) != 0
    }
    __mem8(ptr + n * 8 + i, hit ? 1 : 0)
    if hit { ready += 1 }
  }
  return ready
}

// ---- devices ------------------------------------------------------------------------
// The C runtime's ink_dev_*: ids slot | generation << 8; INK_ALLOW_DEV; results >= 0 ok,
// -1 not allowed, -2 cannot open, -3 failed, -5 not an open device, -6 too many,
// -7 invalid argument, -9 end of input. 32 devices at __state_addr() + 200704, 32 bytes
// each: handle, generation, in use, serial line.

fn __nat_dev(s: Int) -> Int { return __nat_st() + 200704 + 32 * s }

fn __nat_dev_slot(id: Int) -> Int {
  let s = id & 255
  if id < 0 || s >= 32 { return -1 }
  let d = __nat_dev(s)
  if __peek64(d + 16) == 0 || __peek64(d + 8) != (id >> 8) { return -1 }
  return s
}

// whether name is in the comma separated list of environment variable `var_` ("*": all; no list: all)
fn __nat_listed(var_: Str, name: Str) -> Bool {
  if __nat_trusted() { return true }
  match __nat_getenv(var_) {
    none { return true }
    some(list) {
      for e in split(list, ",") {
        if e == "*" || e == name { return true }
      }
      return false
    }
  }
}

fn __nat_dev_ms(x: Int) -> Int { return __nat_net_now() }

fn __nat_dev_open(ptr: Int, n: Int) -> Int {
  if n <= 0 || n >= 1016 || ptr < 0 || ptr + n > 65536 { return -7 }
  let b: [Int] = []
  for i in 0..n {
    let c = __load8(ptr + i)
    if c == 0 { return -7 }
    push(b, c)
  }
  let name = from_bytes(b)
  if !__nat_listed("INK_ALLOW_DEV", name) { return -1 }
  var slot = -1
  for k in 0..32 {
    if slot < 0 && __peek64(__nat_dev(k) + 16) == 0 { slot = k }
  }
  if slot < 0 { return -6 }
  var h = -1
  var serial = false
  if __nat_windows() {
    // "COM12" needs the device prefix
    let full = __nat_cstr(starts_with(name, "\\") ? name : "\\\\.\\" + name)
    let w = __str_new(2200)
    if __wn(__W_TOWIDE, 65001, 8, __str_addr(full), -1, __str_addr(w), 1050, 0, 0) <= 0 { return -7 }
    for access in [-1073741824, -2147483648, 1073741824] {
      if h == -1 { h = __win(__W_CREATEFILE, __str_addr(w), access, 3, 0, 3, 0, 0, 0, 0, 0) }
    }
    if h == -1 { return -2 }
    let dcb = __nat_st() + 102528
    for i in 0..28 { __poke8(dcb + i, 0) }
    __poke32(dcb, 28)
    serial = __w2(62, h, dcb) != 0
  } else {
    let c = __nat_cstr(name)
    // O_NOCTTY | O_NONBLOCK | O_CLOEXEC, read and write if possible
    for mode in [2, 0, 1] {
      if h < 0 { h = __s4(257, -100, __str_addr(c), mode | 256 | 2048 | 524288, 0) }
    }
    if h < 0 { return -2 }
    serial = __s3(16, h, 21505, __nat_st() + 102528) == 0
  }
  let d = __nat_dev(slot)
  let gen = __peek64(d + 8) + 1
  __poke64(d, h)
  __poke64(d + 8, gen)
  __poke64(d + 16, 1)
  __poke64(d + 24, serial ? 1 : 0)
  return (gen << 8) | slot
}

fn __nat_dev_close(id: Int) -> Int {
  let s = __nat_dev_slot(id)
  if s < 0 { return -5 }
  __nat_close_handle(__peek64(__nat_dev(s)))
  __poke64(__nat_dev(s) + 16, 0)
  return 0
}

// the termios speed code of a baud rate, or -1
fn __nat_baud(baud: Int) -> Int {
  let rates = [50, 75, 110, 134, 150, 200, 300, 600, 1200, 1800, 2400, 4800, 9600, 19200, 38400]
  for i in 0..len(rates) {
    if rates[i] == baud { return i + 1 }
  }
  let high = [57600, 115200, 230400, 460800, 500000, 576000, 921600, 1000000, 1152000, 1500000, 2000000]
  for i in 0..len(high) {
    if high[i] == baud { return 4097 + i }
  }
  return -1
}

fn __nat_dev_serial(id: Int, baud: Int) -> Int {
  let s = __nat_dev_slot(id)
  if s < 0 { return -5 }
  let d = __nat_dev(s)
  if baud < 50 || baud > 4000000 || __peek64(d + 24) == 0 { return -7 }
  let h = __peek64(d)
  let t = __nat_st() + 102528
  if __nat_windows() {
    for i in 0..28 { __poke8(t + i, 0) }
    __poke32(t, 28)
    if __w2(62, h, t) == 0 { return -3 }
    __poke32(t + 4, baud)
    // binary, no parity check or flow control, DTR and RTS on (other flags as they were)
    __poke32(t + 8, (__peek32(t + 8) & -31552) | 4113)
    __poke8(t + 18, 8)
    __poke8(t + 19, 0)
    __poke8(t + 20, 0)
    return __w2(63, h, t) != 0 ? 0 : -7
  }
  let sp = __nat_baud(baud)
  if sp < 0 { return -7 }
  // struct termios: iflag, oflag, cflag, lflag (4 bytes each), line, cc[19]
  if __s3(16, h, 21505, t) != 0 { return -3 }
  __poke32(t, __peek32(t) & -7404)
  __poke32(t + 4, __peek32(t + 4) & -2)
  __poke32(t + 12, __peek32(t + 12) & -32844)
  __poke32(t + 8, ((__peek32(t + 8) & -2147487600 & 2147483647 & -4144 & -369) | 48 | 128 | 2048 | sp) & 4294967295)
  __poke8(t + 17 + 6, 0)
  __poke8(t + 17 + 5, 0)
  return __s3(16, h, 21506, t) == 0 ? 0 : -3
}

fn __nat_dev_read(id: Int, ptr: Int, max_: Int, timeout_ms: Int) -> Int {
  let s = __nat_dev_slot(id)
  if s < 0 { return -5 }
  if max_ < 1 || max_ > 32768 || timeout_ms < 1 || ptr < 0 || ptr + max_ > 65536 { return -7 }
  let t = min(timeout_ms, 600000)
  let d = __nat_dev(s)
  let h = __peek64(d)
  let serial = __peek64(d + 24) != 0
  let tmp = __nat_st() + 102528
  if __nat_windows() {
    __poke32(tmp + 64, 0)
    if serial {
      // as soon as one byte is there, or when the time is over
      __poke32(tmp, -1)
      __poke32(tmp + 4, -1)
      __poke32(tmp + 8, t)
      __poke32(tmp + 12, 0)
      __poke32(tmp + 16, 0)
      if __w2(64, h, tmp) == 0 { return -3 }
      if __wn(__W_READFILE, h, __mem_addr(ptr), max_, tmp + 64, 0, 0, 0, 0) == 0 { return -3 }
      return __peek32(tmp + 64)
    }
    if __w1(__W_GETFILETYPE, h) == 3 {
      let start = __nat_net_now()
      while true {
        __poke32(tmp + 72, 0)
        if __wn(65, h, 0, 0, 0, tmp + 72, 0, 0, 0) == 0 { return __w0(__W_LASTERROR) == 109 ? -9 : -3 }
        if __peek32(tmp + 72) > 0 { break }
        if __nat_net_now() - start >= t { return 0 }
        let _ = __w1(__W_SLEEP, 1)
      }
    }
    if __wn(__W_READFILE, h, __mem_addr(ptr), max_, tmp + 64, 0, 0, 0, 0) == 0 { return __w0(__W_LASTERROR) == 109 ? -9 : -3 }
    let got = __peek32(tmp + 64)
    return got == 0 ? -9 : got
  }
  let start = __nat_net_now()
  while true {
    let left = t - (__nat_net_now() - start)
    if left <= 0 { return 0 }
    __poke32(tmp, h)
    __poke32(tmp + 4, 1)
    let r = __s3(7, tmp, 1, left)
    if r < 0 {
      if r == -4 { continue }
      return -3
    }
    if r == 0 { return 0 }
    let n = __s3(0, h, __mem_addr(ptr), max_)
    if n > 0 { return n }
    if n == 0 {
      // a serial line with nothing to read reports 0 too: only other devices end
      if !serial { return -9 }
      let _ = __nat_sleep(1)
      continue
    }
    if n != -4 && n != -11 { return -3 }
  }
  return -3
}

fn __nat_dev_write(id: Int, ptr: Int, n: Int, timeout_ms: Int) -> Int {
  let s = __nat_dev_slot(id)
  if s < 0 { return -5 }
  if n < 0 || n > 32768 || timeout_ms < 1 || ptr < 0 || ptr + n > 65536 { return -7 }
  let t = min(timeout_ms, 600000)
  let d = __nat_dev(s)
  let h = __peek64(d)
  let tmp = __nat_st() + 102528
  if __nat_windows() {
    if __peek64(d + 24) != 0 {
      __poke32(tmp, -1)
      __poke32(tmp + 4, 0)
      __poke32(tmp + 8, 0)
      __poke32(tmp + 12, 0)
      __poke32(tmp + 16, t)
      if __w2(64, h, tmp) == 0 { return -3 }
    }
    __poke32(tmp + 64, 0)
    if __wn(__W_WRITEFILE, h, __mem_addr(ptr), n, tmp + 64, 0, 0, 0, 0) == 0 { return -3 }
    return __peek32(tmp + 64)
  }
  let start = __nat_net_now()
  var done = 0
  while done < n {
    let left = t - (__nat_net_now() - start)
    if left <= 0 { break }
    __poke32(tmp, h)
    __poke32(tmp + 4, 4)
    let r = __s3(7, tmp, 1, left)
    if r < 0 {
      if r == -4 { continue }
      return -3
    }
    if r == 0 { break }
    let w = __s3(1, h, __mem_addr(ptr + done), n - done)
    if w > 0 {
      done += w
      continue
    }
    if w == -4 || w == -11 { continue }
    return -3
  }
  return done
}

// ---- foreign functions -------------------------------------------------------------------
// The C runtime's ink_ffi_*: 32 libraries at __state_addr() + 202752 (handle 8, name 264).
// Results >= 0 ok, -1 not allowed, -2 cannot load / no such function, -5 not an open
// library, -6 too many, -7 invalid argument. On Linux a program with FFI is linked
// dynamically, so that the system's loader gives it dlopen and dlsym (__dl_sym).

fn __nat_lib(s: Int) -> Int { return __nat_st() + 202752 + 272 * s }

fn __nat_ffi_name(ptr: Int, n: Int, cap: Int) -> Str? {
  if n <= 0 || n >= cap || ptr < 0 || ptr + n > 65536 { return none }
  let b: [Int] = []
  for i in 0..n {
    let c = __load8(ptr + i)
    if c == 0 { return none }
    push(b, c)
  }
  return some(from_bytes(b))
}

fn __nat_lib_name(s: Int) -> Str {
  let b: [Int] = []
  var i = 0
  while i < 264 && __peek8(__nat_lib(s) + 8 + i) != 0 {
    push(b, __peek8(__nat_lib(s) + 8 + i))
    i += 1
  }
  return from_bytes(b)
}

fn __nat_ffi_open(ptr: Int, n: Int) -> Int {
  let name = __nat_ffi_name(ptr, n, 1024) ?? ""
  if len(name) == 0 { return -7 }
  if !__nat_listed("INK_ALLOW_FFI", name) { return -1 }
  for k in 0..32 {
    if __peek64(__nat_lib(k)) != 0 && __nat_lib_name(k) == name { return k }
  }
  var slot = -1
  for k in 0..32 {
    if slot < 0 && __peek64(__nat_lib(k)) == 0 { slot = k }
  }
  if slot < 0 { return -6 }
  if !__nat_windows() {
    // dlopen(name, RTLD_NOW | RTLD_LOCAL) through the dynamic loader
    let open_ = __dl_sym(0)
    if open_ == 0 { return -2 }
    let cn = __nat_cstr(name)
    let h = __call_ptr(open_, __str_addr(cn), 2, 0, 0, 0, 0, 0, 0)
    if h == 0 { return -2 }
    __poke64(__nat_lib(slot), h)
    for i in 0..264 { __poke8(__nat_lib(slot) + 8 + i, 0) }
    if len(name) < 264 {
      for i in 0..len(name) { __poke8(__nat_lib(slot) + 8 + i, name[i]) }
    }
    return slot
  }
  let c = __nat_cstr(name)
  let w = __str_new(2200)
  if __wn(__W_TOWIDE, 65001, 8, __str_addr(c), -1, __str_addr(w), 1050, 0, 0) <= 0 { return -7 }
  let h = __win(66, __str_addr(w), 0, 0, 0, 0, 0, 0, 0, 0, 0)
  if h == 0 { return -2 }
  __poke64(__nat_lib(slot), h)
  for i in 0..264 { __poke8(__nat_lib(slot) + 8 + i, 0) }
  if len(name) < 264 {
    for i in 0..len(name) { __poke8(__nat_lib(slot) + 8 + i, name[i]) }
  }
  return slot
}

// calls function `name` of library lib with the nargs values at memory 4096; the result at memory 16
fn __nat_ffi_call(lib: Int, ptr: Int, n: Int, nargs: Int) -> Int {
  if lib < 0 || lib >= 32 || __peek64(__nat_lib(lib)) == 0 { return -5 }
  let name = __nat_ffi_name(ptr, n, 256) ?? ""
  if nargs < 0 || nargs > 8 || len(name) == 0 { return -7 }
  let a: [Int] = [0; 8]
  for i in 0..nargs { a[i] = __load64(4096 + 8 * i) }
  let c = __nat_cstr(name)
  var sym = 0
  if __nat_windows() {
    sym = __win(67, __peek64(__nat_lib(lib)), __str_addr(c), 0, 0, 0, 0, 0, 0, 0, 0)
  } else {
    sym = __call_ptr(__dl_sym(1), __peek64(__nat_lib(lib)), __str_addr(c), 0, 0, 0, 0, 0, 0)
  }
  if sym == 0 { return -2 }
  __mem64(16, __call_ptr(sym, a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7]))
  return 0
}

fn __nat_ffi_alloc(size: Int) -> Int {
  if size < 1 || size > 2147483648 { return 0 }
  if __nat_windows() {
    let heap = __win(68, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    return __win(69, heap, 8, size, 0, 0, 0, 0, 0, 0, 0)
  }
  // Linux: its own mapping, with the size kept in front of it
  let total = size + 16
  let p = __sys(9, 0, total, 3, 34, -1, 0)
  if p < 0 && p > -4096 { return 0 }
  __poke64(p, total)
  return p + 16
}

fn __nat_ffi_free(addr: Int) -> Int {
  if addr == 0 { return 0 }
  if __nat_windows() {
    let heap = __win(68, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    let _ = __w3(70, heap, 0, addr)
    return 0
  }
  let _ = __s2(11, addr - 16, __peek64(addr - 16))
  return 0
}

// dir 0: n bytes from memory ptr to address addr; dir 1: from addr to ptr
fn __nat_ffi_copy(addr: Int, ptr: Int, n: Int, dir: Int) -> Int {
  if addr == 0 || n < 0 || n > 32768 || ptr < 0 || ptr + n > 65536 { return -7 }
  for i in 0..n {
    if dir == 0 { __poke8(addr + i, __load8(ptr + i)) } else { __mem8(ptr + i, __peek8(addr + i)) }
  }
  return 0
}

// ---- threads and channels ----------------------------------------------------------------
// The C runtime's contract (ink_thread_*, ink_chan_*). Values arrive as blobs (copies made
// by the runtime, compiler/xthr.ink); this part keeps the tables, queues and waits, under
// the runtime's one lock (__lock / __unlock, __wait / __wake).
//
// __state_addr() + 212992: 256 threads of 48 bytes: generation (8), in use (8), done (8),
//   being waited for (8), context block (8), its mapping size (8)
// __state_addr() + 225280: 4096 channels of 48 bytes: generation (8), in use (8),
//   closed (8), waiting (8), first blob (8), last blob (8); a blob's first 8 bytes link the queue;
//   the count of waiting values at + 196608 + 8 * slot
// A thread's mapping (Linux): its stack (2 MiB), then its context block, then its mark stack.

const __N_THR: Int = 212992
const __N_CHAN: Int = 225280
const __N_CHCOUNT: Int = 421888
const __N_TSTACK: Int = 2097152
const __N_MARK: Int = 2097152

fn __nat_thr(s: Int) -> Int { return __nat_st() + __N_THR + 48 * s }
fn __nat_chan(s: Int) -> Int { return __nat_st() + __N_CHAN + 48 * s }

fn __nat_thr_slot(id: Int) -> Int {
  let s = id & 65535
  if id < 0 || s < 1 || s >= 256 { return -1 }
  let t = __nat_thr(s)
  if __peek64(t + 8) == 0 || __peek64(t) != (id >> 16) { return -1 }
  return s
}

// a zeroed mapping of n bytes, or 0
fn __nat_map(n: Int) -> Int {
  if __nat_windows() { return __win(71, 0, n, 12288, 4, 0, 0, 0, 0, 0, 0) }
  let p = __sys(9, 0, n, 3, 34, -1, 0)
  return (p < 0 && p > -4096) ? 0 : p
}

fn __nat_unmap(p: Int, n: Int) {
  if __nat_windows() { let _ = __w3(72, p, 0, 32768) } else { let _ = __s2(11, p, n) }
}

// the slot of the running thread (0: main)
fn __nat_self() -> Int { return __peek64(__mem_addr(0) + 65808) }

// Starts a thread for the closure copied in blob: its id, -1 when 255 threads are not waited
// for yet, -2 when the system refuses.
fn __natx_thread_start(blob: Int) -> Int {
  let _ = __lock()
  var s = -1
  for k in 1..256 {
    if s < 0 && __peek64(__nat_thr(k) + 8) == 0 { s = k }
  }
  if s < 0 {
    let _ = __unlock()
    let _ = __blob_free(blob)
    return -1
  }
  let t = __nat_thr(s)
  let gen = (__peek64(t) + 1) & 8388607
  __poke64(t, gen)
  __poke64(t + 8, 1)
  __poke64(t + 16, 0)
  __poke64(t + 24, 0)
  let _ = __unlock()
  // the context block (and on Linux the stack before it), then the mark stack
  let stack = __nat_windows() ? 0 : __N_TSTACK
  let size = stack + 65856 + __N_MARK
  let m = __nat_map(size)
  if m == 0 {
    let _ = __lock()
    __poke64(t + 8, 0)
    let _ = __unlock()
    let _ = __blob_free(blob)
    return -2
  }
  let tcb = m + stack
  __poke64(tcb + 65808, s)
  __poke64(tcb + 65816, blob)
  __poke64(tcb + 65768, 8388608)
  __poke64(tcb + 65792, tcb + 65856)
  __poke64(tcb + 65800, tcb + 65856 + __N_MARK)
  if !__nat_windows() {
    __poke64(tcb + 65560, m + stack - 64)
    __poke64(tcb + 65552, m + 262144)
  }
  __poke64(t + 32, tcb)
  __poke64(t + 40, size)
  if __spawn(tcb) < 0 {
    __nat_unmap(m, size)
    let _ = __lock()
    __poke64(t + 8, 0)
    let _ = __unlock()
    let _ = __blob_free(blob)
    return -2
  }
  return s | (gen << 16)
}

// called by the runtime when a thread's function has returned: its heap goes back, it is done
fn __natx_thread_end(s: Int) -> Int {
  let _ = __release_pages(s)
  let _ = __lock()
  __poke64(__nat_thr(s) + 16, 1)
  let _ = __wake()
  let _ = __unlock()
  return 0
}

// Waits until the thread ends and forgets it: 0, -1 for an unknown id (or one already waited
// for), -2 when a thread would wait for itself.
fn __nat_thread_wait(id: Int) -> Int {
  let _ = __lock()
  let s = __nat_thr_slot(id)
  if s >= 0 && s == __nat_self() {
    let _ = __unlock()
    return -2
  }
  if s < 0 || __peek64(__nat_thr(s) + 24) != 0 {
    let _ = __unlock()
    return -1
  }
  let t = __nat_thr(s)
  __poke64(t + 24, 1)
  while __peek64(t + 16) == 0 { let _ = __wait(-1) }
  let _ = __unlock()
  // the system thread itself has to be gone before its memory is
  let tcb = __peek64(t + 32)
  if __nat_windows() {
    let h = __peek64(tcb + 65824)
    let _ = __w2(__W_WAIT, h, -1)
    let _ = __w1(__W_CLOSEHANDLE, h)
    __nat_unmap(tcb, __peek64(t + 40))
  } else {
    // the kernel clears the thread id word when the thread has exited (futex wakes)
    while true {
      let tid = __peek32(tcb + 65824)
      if tid == 0 { break }
      let _ = __sys(202, tcb + 65824, 0, tid, 0, 0, 0)
    }
    __nat_unmap(tcb - __N_TSTACK, __peek64(t + 40))
  }
  let _ = __lock()
  __poke64(t + 8, 0)
  __poke64(t + 24, 0)
  let _ = __unlock()
  return 0
}

// 1 if the thread has ended, 0 if it runs, -1 for an unknown id
fn __nat_thread_done(id: Int) -> Int {
  let _ = __lock()
  let s = __nat_thr_slot(id)
  var r = -1
  if s >= 0 { r = __peek64(__nat_thr(s) + 16) }
  let _ = __unlock()
  return r
}

fn __nat_chan_slot(id: Int) -> Int {
  let s = id & 65535
  if id < 0 || s >= 4096 { return -1 }
  let c = __nat_chan(s)
  if __peek64(c + 8) == 0 || __peek64(c) != (id >> 16) { return -1 }
  return s
}

fn __nat_chcount(s: Int) -> Int { return __nat_st() + __N_CHCOUNT + 8 * s }

// a channel that is closed, empty and not waited on is forgotten
fn __nat_chan_drop(s: Int) {
  let c = __nat_chan(s)
  if __peek64(c + 16) != 0 && __peek64(c + 32) == 0 && __peek64(c + 24) == 0 { __poke64(c + 8, 0) }
}

fn __nat_chan_new() -> Int {
  let _ = __lock()
  var s = -1
  for k in 0..4096 {
    if s < 0 && __peek64(__nat_chan(k) + 8) == 0 { s = k }
  }
  if s < 0 {
    let _ = __unlock()
    return -1
  }
  let c = __nat_chan(s)
  let gen = (__peek64(c) + 1) & 2147483647
  __poke64(c, gen)
  __poke64(c + 8, 1)
  for off in [16, 24, 32, 40] { __poke64(c + off, 0) }
  __poke64(__nat_chcount(s), 0)
  let _ = __unlock()
  return s | (gen << 16)
}

// 0, or 1 when the channel is closed (or unknown): then the blob is freed
fn __natx_chan_send(id: Int, blob: Int) -> Int {
  __poke64(blob, 0)
  let _ = __lock()
  let s = __nat_chan_slot(id)
  if s < 0 || __peek64(__nat_chan(s) + 16) != 0 {
    let _ = __unlock()
    let _ = __blob_free(blob)
    return 1
  }
  let c = __nat_chan(s)
  let tail = __peek64(c + 40)
  if tail != 0 { __poke64(tail, blob) } else { __poke64(c + 32, blob) }
  __poke64(c + 40, blob)
  __poke64(__nat_chcount(s), __peek64(__nat_chcount(s)) + 1)
  let _ = __wake()
  let _ = __unlock()
  return 0
}

// the first blob of channel slot s, taken off its queue (under the lock)
fn __nat_chan_pop(s: Int) -> Int {
  let c = __nat_chan(s)
  let b = __peek64(c + 32)
  let next = __peek64(b)
  __poke64(c + 32, next)
  if next == 0 { __poke64(c + 40, 0) }
  __poke64(__nat_chcount(s), __peek64(__nat_chcount(s)) - 1)
  __nat_chan_drop(s)
  return b
}

fn __nat_deadline(ms: Int) -> Int { return ms >= 0 ? __nat_net_now() + ms : 0 }

// A blob, or -1 when the channel is closed and empty (or unknown), -2 when the time is up.
fn __natx_chan_recv(id: Int, ms0: Int) -> Int {
  var ms = ms0
  if ms > 1099511627776 { ms = -1 }
  let deadline = __nat_deadline(ms)
  let _ = __lock()
  let s = __nat_chan_slot(id)
  if s < 0 {
    let _ = __unlock()
    return -1
  }
  let c = __nat_chan(s)
  let gen = __peek64(c)
  while __peek64(c + 32) == 0 {
    if __peek64(c + 16) != 0 {
      __nat_chan_drop(s)
      let _ = __unlock()
      return -1
    }
    var left = -1
    if ms >= 0 {
      left = deadline - __nat_net_now()
      if left <= 0 {
        let _ = __unlock()
        return -2
      }
    }
    __poke64(c + 24, __peek64(c + 24) + 1)
    let _ = __wait(left)
    __poke64(c + 24, __peek64(c + 24) - 1)
    if __peek64(c + 8) == 0 || __peek64(c) != gen {
      let _ = __unlock()
      return -1
    }
  }
  let b = __nat_chan_pop(s)
  let _ = __unlock()
  return b
}

// A blob of whichever of the n channels (ids at memory ptr) has one; its index at memory
// 36904. -1 when the time is up, -2 when every channel is closed and empty.
fn __natx_chan_recv_any(ptr: Int, n: Int, ms0: Int) -> Int {
  if n < 1 || n > 256 || ptr < 0 || ptr + 8 * n > 65536 { return -2 }
  let ids: [Int] = []
  for i in 0..n { push(ids, __load64(ptr + 8 * i)) }
  var ms = ms0
  if ms > 1099511627776 { ms = -1 }
  let deadline = __nat_deadline(ms)
  // where the search starts turns, so that no channel starves
  let turn = __load64(36912)
  __mem64(36912, turn + 1)
  let _ = __lock()
  while true {
    var open = 0
    let start = turn % n
    for k in 0..n {
      let i = (start + k) % n
      let s = __nat_chan_slot(ids[i])
      if s >= 0 {
        if __peek64(__nat_chan(s) + 32) != 0 {
          let b = __nat_chan_pop(s)
          let _ = __unlock()
          __mem64(36904, i)
          return b
        }
        if __peek64(__nat_chan(s) + 16) == 0 { open += 1 }
      }
    }
    if open == 0 {
      let _ = __unlock()
      return -2
    }
    var left = -1
    if ms >= 0 {
      left = deadline - __nat_net_now()
      if left <= 0 {
        let _ = __unlock()
        return -1
      }
    }
    let _ = __wait(left)
  }
  return -2
}

fn __nat_chan_close(id: Int) -> Int {
  let _ = __lock()
  let s = __nat_chan_slot(id)
  if s >= 0 && __peek64(__nat_chan(s) + 16) == 0 {
    __poke64(__nat_chan(s) + 16, 1)
    let _ = __wake()
    __nat_chan_drop(s)
  }
  let _ = __unlock()
  return 0
}

fn __nat_chan_len(id: Int) -> Int {
  let _ = __lock()
  let s = __nat_chan_slot(id)
  var n = 0
  if s >= 0 { n = __peek64(__nat_chcount(s)) }
  let _ = __unlock()
  return n
}
