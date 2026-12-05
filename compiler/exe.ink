// Executable files for the native back end: PE32+ (Windows x64) and ELF64
// (Linux x86-64). No linker and no C library: the code, the initialized data and
// the size of the zeroed data are laid out here, and references from the code to
// data are patched once the addresses are known.

// A 32-bit RIP-relative field in the code at `at` that refers to offset `off`
// of section `sect` (SECT_DATA or SECT_BSS).
// kind 1 (AArch64): an adrp + add pair at `at`.
struct DFix { at: Int, sect: Int, off: Int, kind: Int }

const SECT_DATA: Int = 1
const SECT_BSS: Int = 2

struct ImportLib { dll: Str, funcs: [Str] }

struct Image {
  code: [Int],
  data: [Int],
  bss: Int,
  entry: Int,               // offset of the entry point in the code
  dfix: [DFix],
  imports: [ImportLib],     // Windows only: placed at the start of the data
  stack: Int,               // Windows: stack reserved (and committed) for the main thread
  dynsyms: [Str],           // Linux: functions of shared libraries (the program is then linked
  needed: [Str],            // dynamically against `needed`), their addresses at data offset `got`
  got: Int,
  arch: Int                 // ARCH_X64 or ARCH_A64
}

fn put_u16(b: [Int], at: Int, v: Int) {
  b[at] = v & 255
  b[at + 1] = (v >> 8) & 255
}

fn put_u32(b: [Int], at: Int, v: Int) {
  for k in 0..4 { b[at + k] = (v >> (8 * k)) & 255 }
}

fn put_u64(b: [Int], at: Int, v: Int) {
  for k in 0..8 { b[at + k] = (v >> (8 * k)) & 255 }
}

fn put_str(b: [Int], at: Int, s: Str) {
  for i in 0..len(s) { b[at + i] = s[i] }
}

fn align_up(v: Int, a: Int) -> Int { return (v + a - 1) / a * a }

fn zeros(n: Int) -> [Int] { return [0; n] }

// ---- Windows imports -----------------------------------------------------------

// Where the import tables go in the data section: the offset of each function's
// address slot ("dll!name"), and the total size. The slots are filled by the loader.
struct ImportLayout { slots: Map<Int>, size: Int, idt_size: Int, iat_start: Int, iat_size: Int }

fn import_layout(libs: [ImportLib]) -> ImportLayout {
  let slots: Map<Int> = map_new()
  let idt = (len(libs) + 1) * 20
  var off = idt
  // lookup tables (ILT) first, then the address tables (IAT), each zero-terminated
  for lib in libs { off += (len(lib.funcs) + 1) * 8 }
  let iat_start = off
  for lib in libs {
    for f in lib.funcs {
      map_set(slots, lib.dll + "!" + f, off)
      map_set(slots, f, off)
      off += 8
    }
    off += 8
  }
  let iat_size = off - iat_start
  for lib in libs {
    for f in lib.funcs { off += align_up(2 + len(f) + 1, 2) }
    off += align_up(len(lib.dll) + 1, 2)
  }
  return ImportLayout(slots: slots, size: align_up(off, 16), idt_size: idt, iat_start: iat_start, iat_size: iat_size)
}

// Writes the import tables into data[0 .. layout.size) for a data section at `rva`.
fn write_imports(data: [Int], libs: [ImportLib], rva: Int) {
  let lay = import_layout(libs)
  var ilt = lay.idt_size
  var iat = lay.iat_start
  var names = lay.iat_start + lay.iat_size
  for i in 0..len(libs) {
    let lib = libs[i]
    let d = i * 20
    put_u32(data, d, rva + ilt)          // OriginalFirstThunk
    put_u32(data, d + 12, 0)             // Name, below
    put_u32(data, d + 16, rva + iat)     // FirstThunk
    for f in lib.funcs {
      put_u16(data, names, 0)
      put_str(data, names + 2, f)
      put_u64(data, ilt, rva + names)
      put_u64(data, iat, rva + names)
      names += align_up(2 + len(f) + 1, 2)
      ilt += 8
      iat += 8
    }
    ilt += 8
    iat += 8
    put_u32(data, d + 12, rva + names)
    put_str(data, names, lib.dll)
    names += align_up(len(lib.dll) + 1, 2)
  }
}

fn patch_fixes(img: Image, text_addr: Int, data_addr: Int, bss_addr: Int) {
  for f in img.dfix {
    var target = data_addr + f.off
    if f.sect == SECT_BSS { target = bss_addr + f.off }
    if f.kind == 1 {
      let pc = text_addr + f.at
      let pages = (target >> 12) - (pc >> 12)
      or_u32(img.code, f.at, ((pages & 3) << 29) | (((pages >> 2) & 0x7FFFF) << 5))
      or_u32(img.code, f.at + 4, (target & 0xFFF) << 10)
    } else {
      let rel = target - (text_addr + f.at + 4)
      put_u32(img.code, f.at, rel)
    }
  }
}

// ---- PE32+ -----------------------------------------------------------------------

fn build_pe(img: Image) -> [Int] {
  let file_align = 512
  let sect_align = 4096
  let headers = align_up(64 + 4 + 20 + 240 + 3 * 40, file_align)
  let text_rva = sect_align
  let text_size = len(img.code)
  let data_rva = align_up(text_rva + text_size, sect_align)
  let lay = import_layout(img.imports)
  let data_size = max(len(img.data), 16)
  let bss_rva = align_up(data_rva + data_size, sect_align)
  let bss_size = max(img.bss, 16)
  let image_size = align_up(bss_rva + bss_size, sect_align)
  write_imports(img.data, img.imports, data_rva)
  patch_fixes(img, text_rva, data_rva, bss_rva)

  let text_raw = align_up(text_size, file_align)
  let data_raw = align_up(data_size, file_align)
  let out = zeros(headers + text_raw + data_raw)
  // DOS header
  put_str(out, 0, "MZ")
  put_u32(out, 60, 64)
  // PE signature and COFF header
  put_str(out, 64, "PE")
  let coff = 68
  put_u16(out, coff, img.arch == ARCH_A64 ? 43620 : 34404)   // ARM64 or AMD64
  put_u16(out, coff + 2, 3)          // sections
  put_u16(out, coff + 16, 240)       // size of the optional header
  // executable, large address aware, no relocations; ARM64 Windows loads only relocatable
  // images: the code addresses everything relative to itself, so there is nothing to fix up
  put_u16(out, coff + 18, img.arch == ARCH_A64 ? 34 : 35)
  // optional header
  let o = coff + 20
  put_u16(out, o, 523)               // PE32+
  out[o + 2] = 1
  put_u32(out, o + 4, text_raw)
  put_u32(out, o + 8, data_raw)
  put_u32(out, o + 12, bss_size)
  put_u32(out, o + 16, text_rva + img.entry)
  put_u32(out, o + 20, text_rva)
  put_u64(out, o + 24, 5368709120)   // image base 0x140000000
  put_u32(out, o + 32, sect_align)
  put_u32(out, o + 36, file_align)
  put_u16(out, o + 40, 6)            // OS version 6.0
  put_u16(out, o + 48, 6)            // subsystem version 6.0
  put_u32(out, o + 56, image_size)
  put_u32(out, o + 60, headers)
  put_u16(out, o + 68, 3)            // console
  // NX compatible, terminal server aware (ARM64: also dynamic base, high-entropy addresses)
  put_u16(out, o + 70, img.arch == ARCH_A64 ? 33120 : 33024)
  put_u64(out, o + 72, img.stack)    // stack reserve
  put_u64(out, o + 80, img.stack)    // stack commit: all of it (no stack probes needed)
  put_u64(out, o + 88, 1048576)      // heap reserve
  put_u64(out, o + 96, 4096)         // heap commit
  put_u32(out, o + 108, 16)          // data directories
  let dd = o + 112
  if len(img.imports) > 0 {
    put_u32(out, dd + 8, data_rva)                    // import table
    put_u32(out, dd + 12, lay.idt_size)
    put_u32(out, dd + 96, data_rva + lay.iat_start)   // import address table
    put_u32(out, dd + 100, lay.iat_size)
  }
  // section headers
  let s = o + 240
  put_str(out, s, ".text")
  put_u32(out, s + 8, text_size)
  put_u32(out, s + 12, text_rva)
  put_u32(out, s + 16, text_raw)
  put_u32(out, s + 20, headers)
  put_u32(out, s + 36, 1610612768)   // code, execute, read
  put_str(out, s + 40, ".data")
  put_u32(out, s + 48, data_size)
  put_u32(out, s + 52, data_rva)
  put_u32(out, s + 56, data_raw)
  put_u32(out, s + 60, headers + text_raw)
  put_u32(out, s + 76, 3221225536)   // initialized data, read, write
  put_str(out, s + 80, ".bss")
  put_u32(out, s + 88, bss_size)
  put_u32(out, s + 92, bss_rva)
  put_u32(out, s + 116, 3221225600)  // uninitialized data, read, write
  for i in 0..text_size { out[headers + i] = img.code[i] }
  for i in 0..len(img.data) { out[headers + text_raw + i] = img.data[i] }
  return out
}

// ---- ELF64 -----------------------------------------------------------------------

fn build_elf(img: Image) -> [Int] {
  if len(img.dynsyms) > 0 { return build_elf_dyn(img) }
  let base = 4194304                 // 0x400000
  // ARM64 Linux kernels may use 64 KiB pages
  let page = img.arch == ARCH_A64 ? 65536 : 4096
  let text_off = page
  let text_size = len(img.code)
  let data_off = align_up(text_off + text_size, page)
  let data_size = len(img.data)
  let bss_off = align_up(data_off + data_size, 16)
  let text_addr = base + text_off
  let data_addr = base + data_off
  let bss_addr = base + bss_off
  patch_fixes(img, text_addr, data_addr, bss_addr)

  let out = zeros(data_off + data_size)
  // ELF header
  put_u32(out, 0, 1179403647)        // 0x7f 'E' 'L' 'F'
  out[4] = 2                         // 64-bit
  out[5] = 1                         // little endian
  out[6] = 1
  put_u16(out, 16, 2)                // executable
  put_u16(out, 18, img.arch == ARCH_A64 ? 183 : 62)   // AArch64 or x86-64
  put_u32(out, 20, 1)
  put_u64(out, 24, text_addr + img.entry)
  put_u64(out, 32, 64)               // program headers
  put_u16(out, 52, 64)
  put_u16(out, 54, 56)
  put_u16(out, 56, 3)
  put_u16(out, 58, 64)
  // PT_LOAD: headers and code, read + execute
  var p = 64
  put_u32(out, p, 1)
  put_u32(out, p + 4, 5)
  put_u64(out, p + 8, 0)
  put_u64(out, p + 16, base)
  put_u64(out, p + 24, base)
  put_u64(out, p + 32, text_off + text_size)
  put_u64(out, p + 40, text_off + text_size)
  put_u64(out, p + 48, page)
  // PT_LOAD: data and zeroed data, read + write
  p += 56
  put_u32(out, p, 1)
  put_u32(out, p + 4, 6)
  put_u64(out, p + 8, data_off)
  put_u64(out, p + 16, data_addr)
  put_u64(out, p + 24, data_addr)
  put_u64(out, p + 32, data_size)
  put_u64(out, p + 40, bss_off - data_off + img.bss)
  put_u64(out, p + 48, page)
  // PT_GNU_STACK: a stack that is not executable
  p += 56
  put_u32(out, p, 1685382481)
  put_u32(out, p + 4, 6)
  put_u64(out, p + 48, 16)
  for i in 0..text_size { out[text_off + i] = img.code[i] }
  for i in 0..data_size { out[data_off + i] = img.data[i] }
  return out
}

// An ELF64 executable linked dynamically: the system's dynamic loader
// (/lib64/ld-linux-x86-64.so.2) loads the `needed` libraries and stores the
// addresses of `dynsyms` at data offset `got` before the program starts. The
// loader's tables (interpreter name, symbols, strings, hash, relocations) share
// the first page with the headers; the dynamic section follows the data.
fn build_elf_dyn(img: Image) -> [Int] {
  let a64 = img.arch == ARCH_A64
  let base = 4194304
  let page = a64 ? 65536 : 4096
  let nph = 6
  // tables in the first page
  let interp = a64 ? "/lib/ld-linux-aarch64.so.1" : "/lib64/ld-linux-x86-64.so.2"
  let interp_off = 64 + 56 * nph
  let strs: [Int] = [0]
  let name_off: [Int] = []
  for n in img.needed {
    push(name_off, len(strs))
    for i in 0..len(n) { push(strs, n[i]) }
    push(strs, 0)
  }
  let sym_name: [Int] = []
  for n in img.dynsyms {
    push(sym_name, len(strs))
    for i in 0..len(n) { push(strs, n[i]) }
    push(strs, 0)
  }
  let str_off = align_up(interp_off + len(interp) + 1, 8)
  let sym_off = align_up(str_off + len(strs), 8)
  let nsyms = len(img.dynsyms) + 1
  let hash_off = sym_off + 24 * nsyms
  let rela_off = align_up(hash_off + 4 * (2 + 1 + nsyms), 8)
  let tables_end = rela_off + 24 * len(img.dynsyms)
  if tables_end > page { panic("native back end: dynamic tables do not fit in the first page") }
  let text_off = page
  let text_size = len(img.code)
  let data_off = align_up(text_off + text_size, page)
  let dyn_rel = align_up(len(img.data), 16)
  let ndyn = len(img.needed) + 10
  let data_size = dyn_rel + 16 * ndyn
  let bss_off = align_up(data_off + data_size, 16)
  let text_addr = base + text_off
  let data_addr = base + data_off
  let bss_addr = base + bss_off
  patch_fixes(img, text_addr, data_addr, bss_addr)

  let out = zeros(data_off + data_size)
  put_u32(out, 0, 1179403647)
  out[4] = 2
  out[5] = 1
  out[6] = 1
  put_u16(out, 16, 2)
  put_u16(out, 18, a64 ? 183 : 62)
  put_u32(out, 20, 1)
  put_u64(out, 24, text_addr + img.entry)
  put_u64(out, 32, 64)
  put_u16(out, 52, 64)
  put_u16(out, 54, 56)
  put_u16(out, 56, nph)
  put_u16(out, 58, 64)
  var p = 64
  // PT_PHDR
  put_u32(out, p, 6)
  put_u32(out, p + 4, 4)
  put_u64(out, p + 8, 64)
  put_u64(out, p + 16, base + 64)
  put_u64(out, p + 24, base + 64)
  put_u64(out, p + 32, 56 * nph)
  put_u64(out, p + 40, 56 * nph)
  put_u64(out, p + 48, 8)
  p += 56
  // PT_INTERP
  put_u32(out, p, 3)
  put_u32(out, p + 4, 4)
  put_u64(out, p + 8, interp_off)
  put_u64(out, p + 16, base + interp_off)
  put_u64(out, p + 24, base + interp_off)
  put_u64(out, p + 32, len(interp) + 1)
  put_u64(out, p + 40, len(interp) + 1)
  put_u64(out, p + 48, 1)
  p += 56
  // PT_LOAD: headers, tables and code
  put_u32(out, p, 1)
  put_u32(out, p + 4, 5)
  put_u64(out, p + 16, base)
  put_u64(out, p + 24, base)
  put_u64(out, p + 32, text_off + text_size)
  put_u64(out, p + 40, text_off + text_size)
  put_u64(out, p + 48, page)
  p += 56
  // PT_LOAD: data, dynamic section, zeroed data
  put_u32(out, p, 1)
  put_u32(out, p + 4, 6)
  put_u64(out, p + 8, data_off)
  put_u64(out, p + 16, data_addr)
  put_u64(out, p + 24, data_addr)
  put_u64(out, p + 32, data_size)
  put_u64(out, p + 40, bss_off - data_off + img.bss)
  put_u64(out, p + 48, page)
  p += 56
  // PT_DYNAMIC
  put_u32(out, p, 2)
  put_u32(out, p + 4, 6)
  put_u64(out, p + 8, data_off + dyn_rel)
  put_u64(out, p + 16, data_addr + dyn_rel)
  put_u64(out, p + 24, data_addr + dyn_rel)
  put_u64(out, p + 32, 16 * ndyn)
  put_u64(out, p + 40, 16 * ndyn)
  put_u64(out, p + 48, 8)
  p += 56
  // PT_GNU_STACK
  put_u32(out, p, 1685382481)
  put_u32(out, p + 4, 6)
  put_u64(out, p + 48, 16)
  // tables
  put_str(out, interp_off, interp)
  for i in 0..len(strs) { out[str_off + i] = strs[i] }
  for k in 0..len(img.dynsyms) {
    let e = sym_off + 24 * (k + 1)
    put_u32(out, e, sym_name[k])
    out[e + 4] = 18                  // global function
  }
  // a hash table with one bucket and no defined symbols
  put_u32(out, hash_off, 1)
  put_u32(out, hash_off + 4, nsyms)
  for k in 0..len(img.dynsyms) {
    let r = rela_off + 24 * k
    put_u64(out, r, data_addr + img.got + 8 * k)
    put_u64(out, r + 8, ((k + 1) << 32) | (a64 ? 1025 : 6))   // R_AARCH64_GLOB_DAT / R_X86_64_GLOB_DAT
  }
  for i in 0..text_size { out[text_off + i] = img.code[i] }
  for i in 0..len(img.data) { out[data_off + i] = img.data[i] }
  // the dynamic section
  var d = data_off + dyn_rel
  for k in 0..len(img.needed) {
    put_u64(out, d, 1)
    put_u64(out, d + 8, name_off[k])
    d += 16
  }
  let tags = [4, base + hash_off, 5, base + str_off, 6, base + sym_off, 10, len(strs), 11, 24,
    7, base + rela_off, 8, 24 * len(img.dynsyms), 9, 24, 30, 8]
  var t = 0
  while t < len(tags) {
    put_u64(out, d, tags[t])
    put_u64(out, d + 8, tags[t + 1])
    d += 16
    t += 2
  }
  return out
}
