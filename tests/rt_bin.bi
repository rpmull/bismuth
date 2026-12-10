// rt_bin: readers for the executable formats bic writes, enough for the
// tests' checks (what Go's debug/elf, debug/pe and debug/macho gave the Go
// harness): ELF64, PE32+ and Mach-O 64, little-endian.

// ---------------------------------------------------------------- bytes

fn le16(view List<u8> b, int i) : int {
    if i < 0 || i + 2 > b.len() { return 0; }
    int(b[i]) | (int(b[i + 1]) << 8)
}

fn le32(view List<u8> b, int i) : int {
    if i < 0 || i + 4 > b.len() { return 0; }
    int(b[i]) | (int(b[i + 1]) << 8) | (int(b[i + 2]) << 16) | (int(b[i + 3]) << 24)
}

fn le64(view List<u8> b, int i) : int {
    if i < 0 || i + 8 > b.len() { return 0; }
    le32(b, i) | (le32(b, i + 4) << 32)
}

fn be32(view List<u8> b, int i) : int {
    if i < 0 || i + 4 > b.len() { return 0; }
    (int(b[i]) << 24) | (int(b[i + 1]) << 16) | (int(b[i + 2]) << 8) | int(b[i + 3])
}

// cstrAt reads a NUL-terminated string at i (to the end when unterminated).
fn cstrAt(view List<u8> b, int i) : str {
    if i < 0 || i >= b.len() { return ""; }
    var sb = StrBuf.new();
    var j = i;
    while j < b.len() && b[j] != u8(0) {
        ref sb.writeByte(b[j]);
        j += 1;
    }
    ref sb.take()
}

// fixedStr reads a NUL-padded name of n bytes.
fn fixedStr(view List<u8> b, int i, int n) : str {
    var sb = StrBuf.new();
    var j = i;
    while j < i + n && j < b.len() && b[j] != u8(0) {
        ref sb.writeByte(b[j]);
        j += 1;
    }
    ref sb.take()
}

// slice copies b[a : a + n], clamped to b.
fn slice(view List<u8> b, int a, int n) : List<u8> {
    var out = List<u8>();
    var lo = a < 0 ? 0 : a;
    var hi = a + n > b.len() ? b.len() : a + n;
    if hi > lo {
        ref out.reserve(hi - lo);
        for i in lo..hi { ref out.push(b[i]); }
    }
    out
}

// text is the bytes b[a : a + n] as a string.
fn text(view List<u8> b, int a, int n) : str {
    var sb = StrBuf.new();
    var hi = a + n > b.len() ? b.len() : a + n;
    var i = a < 0 ? 0 : a;
    while i < hi {
        ref sb.writeByte(b[i]);
        i += 1;
    }
    ref sb.take()
}

fn hasPrefix(view List<u8> b, view str p) : bool {
    if b.len() < p.len() { return false; }
    for i in 0..p.len() {
        if b[i] != p.byteAt(i) { return false; }
    }
    true
}

fn hasSuffix(view List<u8> b, view str p) : bool {
    if b.len() < p.len() { return false; }
    let off = b.len() - p.len();
    for i in 0..p.len() {
        if b[off + i] != p.byteAt(i) { return false; }
    }
    true
}

// find returns the first index of needle in b at or after from, or -1.
fn find(view List<u8> b, view str needle, int from = 0) : int {
    let n = needle.len();
    if n == 0 { return from; }
    let first = needle.byteAt(0);
    var i = from;
    while i + n <= b.len() {
        if b[i] == first {
            var ok = true;
            for k in 1..n {
                if b[i + k] != needle.byteAt(k) {
                    ok = false;
                    break;
                }
            }
            if ok { return i; }
        }
        i += 1;
    }
    -1
}

fn sameBytes(view List<u8> a, view List<u8> b) : bool {
    if a.len() != b.len() { return false; }
    for i in 0..a.len() {
        if a[i] != b[i] { return false; }
    }
    true
}

fn hasStr(view List<str> xs, view str s) : bool {
    for x in xs {
        if x == s { return true; }
    }
    false
}

// ---------------------------------------------------------------- ELF

const EM_X86_64 = 62;
const EM_AARCH64 = 183;
const ET_EXEC = 2;
const ET_DYN = 3;
const PT_LOAD = 1;
const SHF_ALLOC = 2;
const SHT_NOBITS = 8;
const DT_NEEDED = 1;
const DT_RUNPATH = 29;

struct ElfSec {
    str name;
    int typ;
    int flags;
    int addr;
    int off;
    int size;
    int link;
}

struct ElfProg {
    int typ;
    int flags;
    int off;
    int vaddr;
    int filesz;
    int memsz;
    int align;
}

struct Elf {
    str err = "";
    int typ = 0;
    int machine = 0;
    List<ElfSec> secs = [];
    List<ElfProg> progs = [];
}

fn parseElf(view List<u8> b) : Elf {
    var e = Elf {};
    if b.len() < 64 || !hasPrefix(b, "\x7fELF") {
        e.err = "not an ELF file";
        return e;
    }
    if b[4] != u8(2) || b[5] != u8(1) {
        e.err = "not a little-endian ELF64 file";
        return e;
    }
    e.typ = le16(b, 16);
    e.machine = le16(b, 18);
    let phoff = le64(b, 32);
    let shoff = le64(b, 40);
    let phentsize = le16(b, 54);
    let phnum = le16(b, 56);
    let shentsize = le16(b, 58);
    let shnum = le16(b, 60);
    let shstrndx = le16(b, 62);
    for i in 0..phnum {
        let p = phoff + i * phentsize;
        if p + 56 > b.len() {
            e.err = "program header {i} out of the file";
            return e;
        }
        ref e.progs.push(ElfProg { typ: le32(b, p), flags: le32(b, p + 4), off: le64(b, p + 8), vaddr: le64(b, p + 16),
            filesz: le64(b, p + 32), memsz: le64(b, p + 40), align: le64(b, p + 48) });
    }
    for i in 0..shnum {
        let s = shoff + i * shentsize;
        if s + 64 > b.len() {
            e.err = "section header {i} out of the file";
            return e;
        }
        ref e.secs.push(ElfSec { name: "", typ: le32(b, s + 4), flags: le64(b, s + 8), addr: le64(b, s + 16),
            off: le64(b, s + 24), size: le64(b, s + 32), link: le32(b, s + 40) });
    }
    if shstrndx < e.secs.len() {
        let strs = e.secs[shstrndx].off;
        for i in 0..e.secs.len() {
            let nameOff = le32(b, shoff + i * shentsize);
            e.secs[i].name = cstrAt(b, strs + nameOff);
        }
    }
    e
}

fn elfSection(view Elf e, view str name) : ElfSec? {
    for s in e.secs {
        if s.name == name { return s; }
    }
    null
}

fn elfSecData(view List<u8> b, view ElfSec s) : List<u8> {
    if s.typ == SHT_NOBITS { return List<u8>(); }
    slice(b, s.off, s.size)
}

// elfDyn returns the strings of the dynamic entries with this tag
// (DT_NEEDED: the imported libraries; DT_RUNPATH).
fn elfDyn(view List<u8> b, view Elf e, int tag) : List<str> {
    var out = List<str>();
    let dyn = elfSection(e, ".dynamic");
    if dyn == null || dyn.link >= e.secs.len() { return out; }
    let strs = e.secs[dyn.link].off;
    var p = dyn.off;
    while p + 16 <= dyn.off + dyn.size {
        let t = le64(b, p);
        if t == 0 { break; }
        if t == tag { ref out.push(cstrAt(b, strs + le64(b, p + 8))); }
        p += 16;
    }
    out
}

// ---------------------------------------------------------------- PE

const PE_MACHINE_AMD64 = 0x8664;
const PE_MACHINE_ARM64 = 0xaa64;
const PE_SUBSYSTEM_GUI = 2;
const PE_SUBSYSTEM_CUI = 3;
const PE_DYNAMIC_BASE = 0x40;

struct PeSec {
    str name;
    int vsize;
    int va;
    int rawSize;
    int rawOff;
}

struct Pe {
    str err = "";
    int machine = 0;
    int magic = 0;
    int subsystem = 0;
    int dllChars = 0;
    List<int> ddVA = [];
    List<int> ddSize = [];
    List<PeSec> secs = [];
}

fn parsePe(view List<u8> b) : Pe {
    var p = Pe {};
    if b.len() < 64 || !hasPrefix(b, "MZ") {
        p.err = "not a PE file (no MZ header)";
        return p;
    }
    let nt = le32(b, 60);
    if le32(b, nt) != 0x4550 {
        p.err = "not a PE file (no PE signature)";
        return p;
    }
    let coff = nt + 4;
    p.machine = le16(b, coff);
    let nsec = le16(b, coff + 2);
    let optSize = le16(b, coff + 16);
    let opt = coff + 20;
    p.magic = le16(b, opt);
    if p.magic == 0x20b {
        p.subsystem = le16(b, opt + 68);
        p.dllChars = le16(b, opt + 70);
        let n = le32(b, opt + 108);
        for i in 0..n {
            ref p.ddVA.push(le32(b, opt + 112 + i * 8));
            ref p.ddSize.push(le32(b, opt + 116 + i * 8));
        }
    }
    let sh = opt + optSize;
    for i in 0..nsec {
        let s = sh + i * 40;
        if s + 40 > b.len() {
            p.err = "section header {i} out of the file";
            return p;
        }
        ref p.secs.push(PeSec { name: fixedStr(b, s, 8), vsize: le32(b, s + 8), va: le32(b, s + 12),
            rawSize: le32(b, s + 16), rawOff: le32(b, s + 20) });
    }
    p
}

fn peSection(view Pe p, view str name) : PeSec? {
    for s in p.secs {
        if s.name == name { return s; }
    }
    null
}

fn peSecData(view List<u8> b, view PeSec s) : List<u8> { slice(b, s.rawOff, s.rawSize) }

// peOff maps a relative virtual address to a file offset, or -1.
fn peOff(view Pe p, int rva) : int {
    for s in p.secs {
        let size = s.vsize > s.rawSize ? s.vsize : s.rawSize;
        if rva >= s.va && rva < s.va + size {
            let d = rva - s.va;
            return d < s.rawSize ? s.rawOff + d : -1;
        }
    }
    -1
}

// peImports lists the imported functions as "name:dll" (Go's
// ImportedSymbols); imports by ordinal are left out as Go leaves them.
fn peImports(view List<u8> b, view Pe p) : List<str> {
    var out = List<str>();
    if p.ddVA.len() < 2 || p.ddVA[1] == 0 { return out; }
    var d = peOff(p, p.ddVA[1]);
    if d < 0 { return out; }
    loop {
        let lookup = le32(b, d);
        let nameRva = le32(b, d + 12);
        let first = le32(b, d + 16);
        if lookup == 0 && nameRva == 0 && first == 0 { break; }
        let dll = cstrAt(b, peOff(p, nameRva));
        var t = peOff(p, lookup != 0 ? lookup : first);
        while t >= 0 {
            let v = le64(b, t);
            if v == 0 { break; }
            if v >= 0 {
                // a name: the hint, then the name
                let n = peOff(p, v & 0x7fffffff);
                if n >= 0 { ref out.push("{cstrAt(b, n + 2)}:{dll}"); }
            }
            t += 8;
        }
        d += 20;
    }
    out
}

// ---------------------------------------------------------------- Mach-O

const MACHO_CPU_AMD64 = 0x01000007;
const MACHO_TYPE_EXEC = 2;
const MACHO_FLAG_PIE = 0x200000;
const LC_SEGMENT_64 = 0x19;
const LC_SYMTAB = 2;
const LC_DYSYMTAB = 0xb;
const LC_LOAD_DYLIB = 0xc;
const LC_CODE_SIGNATURE = 0x1d;

struct MachoSeg {
    str name;
    int prot;
    int maxprot;
    int fileoff;
    int filesize;
}

struct MachoSec {
    str name;
    str seg;
    int addr;
    int size;
    int off;
}

struct Macho {
    str err = "";
    int cpu = 0;
    int typ = 0;
    int flags = 0;
    List<MachoSeg> segs = [];
    List<MachoSec> secs = [];
    List<str> libs = [];
    List<str> undef = [];   // the undefined (imported) symbols, as Dysymtab lists them
}

fn parseMacho(view List<u8> b) : Macho {
    var m = Macho {};
    if b.len() < 32 || le32(b, 0) != 0xfeedfacf {
        m.err = "not a 64-bit little-endian Mach-O file";
        return m;
    }
    m.cpu = le32(b, 4);
    m.typ = le32(b, 12);
    let ncmds = le32(b, 16);
    m.flags = le32(b, 24);
    var off = 32;
    var symoff = 0;
    var nsyms = 0;
    var stroff = 0;
    var iundef = -1;
    var nundef = 0;
    for i in 0..ncmds {
        let cmd = le32(b, off);
        let size = le32(b, off + 4);
        if size < 8 || off + size > b.len() {
            m.err = "load command {i} out of the file";
            return m;
        }
        if cmd == LC_SEGMENT_64 {
            ref m.segs.push(MachoSeg { name: fixedStr(b, off + 8, 16), maxprot: le32(b, off + 56), prot: le32(b, off + 60),
                fileoff: le64(b, off + 40), filesize: le64(b, off + 48) });
            let nsects = le32(b, off + 64);
            for k in 0..nsects {
                let s = off + 72 + k * 80;
                ref m.secs.push(MachoSec { name: fixedStr(b, s, 16), seg: fixedStr(b, s + 16, 16), addr: le64(b, s + 32),
                    size: le64(b, s + 40), off: le32(b, s + 48) });
            }
        } else if cmd == LC_LOAD_DYLIB {
            ref m.libs.push(cstrAt(b, off + le32(b, off + 8)));
        } else if cmd == LC_SYMTAB {
            symoff = le32(b, off + 8);
            nsyms = le32(b, off + 12);
            stroff = le32(b, off + 16);
        } else if cmd == LC_DYSYMTAB {
            iundef = le32(b, off + 24);
            nundef = le32(b, off + 28);
        }
        off += size;
    }
    if iundef >= 0 {
        for i in iundef..iundef + nundef {
            if i >= nsyms { break; }
            ref m.undef.push(cstrAt(b, stroff + le32(b, symoff + i * 16)));
        }
    }
    m
}

fn machoSection(view Macho m, view str seg, view str name) : MachoSec? {
    for s in m.secs {
        if s.seg == seg && s.name == name { return s; }
    }
    null
}
