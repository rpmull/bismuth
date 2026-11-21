// objlink: links static C code into an executable. It reads ELF
// relocatable objects (.o) and ar archives (.a) of them, for x86-64 and
// AArch64 Linux, and merges them into the elf.Program bic made of the
// Bismuth code before elf.link lays out the image:
//
//   - sections: code goes to text, read-only data to rodata (or relro when
//     it holds absolute pointers, which need dynamic relocations), writable
//     data to data, .data.rel.ro to relro, and zero-filled data to bss;
//     notes, .eh_frame and the sections of a COMDAT group already taken
//     are left out
//   - symbols: Bismuth's, the objects' and the shared libraries' resolve
//     against each other; an archive member is taken when it defines a
//     symbol still undefined, as ld does with --start-group; a symbol
//     nothing defines is imported from the shared libraries the program
//     links (libc), weakly for a weak reference
//   - relocations: the objects' become the Program's code relocations
//     (x86.Reloc, or arm64.Reloc kinds for AArch64), its data relocations
//     (absolute pointers) and its PC-relative data relocations (switch
//     tables); a call to an imported function goes through a stub that
//     jumps through the function's GOT slot (the PLT)
//
// The code must be position independent (cc -fPIC): an executable is a
// PIE, and an absolute address in code, or a PC-relative reference to an
// imported variable (which needs a copy relocation), is an error. Thread
// locals (.tdata, .tbss) and static constructors (.init_array) are not
// supported yet and are errors too.

import util;
import mx86.x86;
import marm64.arm64;
import melf.elf;

// Input is an object file or an archive to link, by name (for messages)
// and contents. A lazy object is linked only when it defines a symbol the
// program needs, as an archive member is.
struct Input {
    str name;
    List<u8> data;
    bool lazy;
}

const EM_X86_64 = 62;
const EM_AARCH64 = 183;

const SHT_PROGBITS = 1;
const SHT_SYMTAB = 2;
const SHT_RELA = 4;
const SHT_NOTE = 7;
const SHT_NOBITS = 8;
const SHT_REL = 9;
const SHT_INIT_ARRAY = 14;
const SHT_FINI_ARRAY = 15;
const SHT_PREINIT_ARRAY = 16;
const SHT_GROUP = 17;
const SHT_SYMTAB_SHNDX = 18;
const SHT_X86_64_UNWIND = 1879048193;

const SHF_WRITE = 1;
const SHF_ALLOC = 2;
const SHF_EXECINSTR = 4;
const SHF_TLS = 1024;
const GRP_COMDAT = 1;

const SHN_UNDEF = 0;
const SHN_ABS = 65521;
const SHN_COMMON = 65522;
const SHN_XINDEX = 65535;

const STB_LOCAL = 0;
const STB_GLOBAL = 1;
const STB_WEAK = 2;
const STT_OBJECT = 1;
const STT_FUNC = 2;
const STT_SECTION = 3;
const STT_FILE = 4;
const STT_TLS = 6;
const STT_GNU_IFUNC = 10;

// x86-64 relocation types
const R_X86_64_NONE = 0;
const R_X86_64_64 = 1;
const R_X86_64_PC32 = 2;
const R_X86_64_PLT32 = 4;
const R_X86_64_GOTPCREL = 9;
const R_X86_64_32 = 10;
const R_X86_64_32S = 11;
const R_X86_64_PC64 = 24;
const R_X86_64_GOTPCRELX = 41;
const R_X86_64_REX_GOTPCRELX = 42;

// AArch64 relocation types
const R_AARCH64_NONE = 0;
const R_AARCH64_ABS64 = 257;
const R_AARCH64_PREL64 = 260;
const R_AARCH64_PREL32 = 261;
const R_AARCH64_ADR_PREL_LO21 = 274;
const R_AARCH64_ADR_PREL_PG_HI21 = 275;
const R_AARCH64_ADR_PREL_PG_HI21_NC = 276;
const R_AARCH64_ADD_ABS_LO12_NC = 277;
const R_AARCH64_LDST8_ABS_LO12_NC = 278;
const R_AARCH64_TSTBR14 = 279;
const R_AARCH64_CONDBR19 = 280;
const R_AARCH64_JUMP26 = 282;
const R_AARCH64_CALL26 = 283;
const R_AARCH64_LDST16_ABS_LO12_NC = 284;
const R_AARCH64_LDST32_ABS_LO12_NC = 285;
const R_AARCH64_LDST64_ABS_LO12_NC = 286;
const R_AARCH64_LDST128_ABS_LO12_NC = 299;
const R_AARCH64_ADR_GOT_PAGE = 311;
const R_AARCH64_LD64_GOT_LO12_NC = 312;

const NO_PLACE = -1;
const DISCARDED = -2;

struct Sec {
    str name;
    int typ;
    int flags;
    int off;
    int size;
    int link;
    int info;
    int align;
}

struct Sym {
    str name;
    int value;
    int size;
    int bind;
    int typ;
    int shndx;
}

// Obj is a relocatable object: a file, or a member of an archive.
struct Obj {
    str name;
    int input;        // its bytes are inputs[input].data[base:base+size]
    int base;
    int size;
    bool lazy;
    bool loaded;
    List<Sec> secs;
    List<Sym> syms;
    // per section: the Program section it went to (NO_PLACE: not linked,
    // DISCARDED: a COMDAT group taken from another object), its offset
    // there and the Program symbol naming its start
    List<int> place;
    List<int> placeOff;
    List<str> secSym;
    // per symbol: the Program symbol made for a local one, "" before
    List<str> localSym;
}

// Def is where a global symbol is defined: an object's symbol, or
// Bismuth's (obj -1).
struct Def {
    int obj;
    int sym;
    bool weak;
    bool common;
}

// Linker is the state of one link.
struct Linker {
    int machine;
    List<Obj> objs;
    util.StrMap defIdx;      // name -> defs index
    List<Def> defs;
    util.StrMap wanted;      // names referenced (not weakly) and not yet defined
    List<str> wantedNames;
    util.StrMap groups;      // COMDAT signatures taken
    util.StrMap used;        // Program symbol names
    util.StrMap stubIdx;     // imported function -> its PLT stub's symbol
    str err;
}

fn rd16(view List<u8> d, int o) : int { int(d[o]) | (int(d[o + 1]) << 8) }
fn rd32(view List<u8> d, int o) : int { int(d[o]) | (int(d[o + 1]) << 8) | (int(d[o + 2]) << 16) | (int(d[o + 3]) << 24) }
fn rd64(view List<u8> d, int o) : int { rd32(d, o) | (rd32(d, o + 4) << 32) }

// cstrAt is the NUL-terminated string at d[o:], ending at most at end.
fn cstrAt(view List<u8> d, int o, int end) : str {
    var n = 0;
    while o + n < end && d[o + n] != u8(0) { n += 1; }
    if n == 0 { return ""; }
    unsafe { core.strFromBytes(d.slot(o), n) }
}

// fieldStr is an ar header field without its trailing spaces.
fn fieldStr(view List<u8> d, int o, int n) : str {
    var k = n;
    while k > 0 && (d[o + k - 1] == u8(32) || d[o + k - 1] == u8(0)) { k -= 1; }
    if k == 0 { return ""; }
    unsafe { core.strFromBytes(d.slot(o), k) }
}

fn parseDec(view str s) : int {
    var v = 0;
    var i = 0;
    while i < s.len() {
        let c = int(s.byteAt(i));
        if c < 48 || c > 57 { return -1; }
        v = v * 10 + c - 48;
        i += 1;
    }
    if s.len() == 0 { return -1; }
    v
}

fn isArchive(view List<u8> d) : bool {
    let magic = "!<arch>\n";
    if d.len() < 8 { return false; }
    var i = 0;
    while i < 8 {
        if d[i] != magic.byteAt(i) { return false; }
        i += 1;
    }
    true
}

fn isThinArchive(view List<u8> d) : bool {
    let magic = "!<thin>\n";
    if d.len() < 8 { return false; }
    var i = 0;
    while i < 8 {
        if d[i] != magic.byteAt(i) { return false; }
        i += 1;
    }
    true
}

fn isElf(view List<u8> d, int o) : bool {
    d.len() >= o + 64 && d[o] == u8(127) && d[o + 1] == u8(69) && d[o + 2] == u8(76) && d[o + 3] == u8(70)
}

fn baseName(view str p) : str {
    var i = p.len() - 1;
    while i >= 0 {
        let c = p.byteAt(i);
        if c == u8(47) || c == u8(92) { return p.sub(i + 1, p.len()); }
        i -= 1;
    }
    "{p}"
}

fn newObj(str name, int input, int base, int size, bool lazy) : Obj {
    Obj {
        name: name, input: input, base: base, size: size, lazy: lazy, loaded: false, secs: List<Sec>(), syms: List<Sym>(),
        place: List<int>(), placeOff: List<int>(), secSym: List<str>(), localSym: List<str>(),
    }
}

// members lists an archive's objects (GNU and BSD formats); the symbol
// index is not read: each member's own symbol table is.
fn members(ref Linker l, view List<u8> d, int input, view str aname) {
    var longNames = 0;
    var longEnd = 0;
    var o = 8;
    while o + 60 <= d.len() {
        let name0 = fieldStr(d, o, 16);
        let size = parseDec(fieldStr(d, o + 48, 10));
        if size < 0 || o + 60 + size > d.len() {
            l.err = "{aname}: malformed archive member header at {o}";
            return;
        }
        var start = o + 60;
        var n = size;
        var name = name0;
        if name0 == "/" || name0 == "/SYM64/" || name0 == "__.SYMDEF" || name0 == "__.SYMDEF SORTED" {
            name = "";
        } else if name0 == "//" {
            longNames = start;
            longEnd = start + size;
            name = "";
        } else if name0.startsWith("#1/") {
            // BSD: the name is the first bytes of the data
            let k = parseDec(name0.sub(3, name0.len()));
            if k < 0 || k > size {
                l.err = "{aname}: malformed archive member name at {o}";
                return;
            }
            name = cstrAt(d, start, start + k);
            start += k;
            n -= k;
            if name.startsWith("__.SYMDEF") { name = ""; }
        } else if name0.startsWith("/") {
            // GNU: an offset into the long names, ending with "/\n"
            let k = parseDec(name0.sub(1, name0.len()));
            if k < 0 || longNames == 0 || longNames + k >= longEnd {
                l.err = "{aname}: bad long member name {name0}";
                return;
            }
            var e = longNames + k;
            while e < longEnd && d[e] != u8(10) { e += 1; }
            name = cstrAt(d, longNames + k, e);
            if name.endsWith("/") { name = name.sub(0, name.len() - 1); }
        } else if name0.endsWith("/") {
            name = name0.sub(0, name0.len() - 1);
        }
        if name != "" {
            if isElf(d, start) {
                ref l.objs.push(newObj("{aname}({name})", input, start, n, true));
            } else if !name.endsWith(".def") && !name.endsWith("__.SYMDEF") {
                // LLVM bitcode, an import library's members and such
                l.err = "{aname}({name}): not an ELF object (built with -flto? build without link-time optimization)";
                return;
            }
        }
        o = start + n;
        if (o & 1) != 0 { o += 1; }
    }
}

// parseObj reads an object's sections and symbols.
fn parseObj(ref Obj o, view List<u8> d, int machine) : str {
    let b = o.base;
    if !isElf(d, b) { return "{o.name}: not an ELF object"; }
    if d[b + 4] != u8(2) || d[b + 5] != u8(1) { return "{o.name}: not a little-endian 64-bit ELF object"; }
    if rd16(d, b + 16) != 1 { return "{o.name}: not a relocatable object (ELF type {rd16(d, b + 16)})"; }
    let m = rd16(d, b + 18);
    if m != machine {
        let want = if machine == EM_AARCH64 { "AArch64 (arm64)" } else { "x86-64" };
        let have = if m == EM_AARCH64 { "AArch64 (arm64)" } else if m == EM_X86_64 { "x86-64" } else { "machine {m}" };
        return "{o.name}: {have} code, but the executable is {want}";
    }
    let shoff = rd64(d, b + 40);
    var shnum = rd16(d, b + 60);
    var shstrndx = rd16(d, b + 62);
    if shoff <= 0 || b + shoff + 64 > b + o.size { return "{o.name}: no section headers"; }
    if shnum == 0 { shnum = rd64(d, b + shoff + 32); }
    if shstrndx == SHN_XINDEX { shstrndx = rd32(d, b + shoff + 40); }
    if shoff + shnum * 64 > o.size || shstrndx >= shnum { return "{o.name}: section headers out of bounds"; }
    var i = 0;
    while i < shnum {
        let h = b + shoff + i * 64;
        let s = Sec {
            name: "", typ: rd32(d, h + 4), flags: rd64(d, h + 8), off: rd64(d, h + 24), size: rd64(d, h + 32),
            link: rd32(d, h + 40), info: rd32(d, h + 44), align: rd64(d, h + 48),
        };
        if s.typ != SHT_NOBITS && s.size > 0 && (s.off < 0 || s.off + s.size > o.size) { return "{o.name}: section {i} out of bounds"; }
        ref o.secs.push(s);
        ref o.place.push(NO_PLACE);
        ref o.placeOff.push(0);
        ref o.secSym.push("");
        i += 1;
    }
    let strs = o.secs[shstrndx];
    i = 0;
    while i < shnum {
        let no = rd32(d, b + shoff + i * 64);
        o.secs[i].name = cstrAt(d, b + strs.off + no, b + strs.off + strs.size);
        i += 1;
    }
    // the symbol table
    i = 0;
    while i < shnum {
        if o.secs[i].typ == SHT_SYMTAB {
            let st = o.secs[i];
            if st.link >= shnum { return "{o.name}: bad symbol table"; }
            let names = o.secs[st.link];
            var hasXindex = false;
            var k = 0;
            while k < shnum {
                if o.secs[k].typ == SHT_SYMTAB_SHNDX { hasXindex = true; }
                k += 1;
            }
            let n = st.size / 24;
            k = 0;
            while k < n {
                let e = b + st.off + k * 24;
                let info = int(d[e + 4]);
                var shndx = rd16(d, e + 6);
                if shndx == SHN_XINDEX {
                    if !hasXindex { return "{o.name}: extended section index without SHT_SYMTAB_SHNDX"; }
                    var x = 0;
                    while x < shnum {
                        if o.secs[x].typ == SHT_SYMTAB_SHNDX { shndx = rd32(d, b + o.secs[x].off + k * 4); }
                        x += 1;
                    }
                }
                let sy = Sym {
                    name: cstrAt(d, b + names.off + rd32(d, e), b + names.off + names.size), value: rd64(d, e + 8),
                    size: rd64(d, e + 16), bind: info >> 4, typ: info & 15, shndx: shndx,
                };
                ref o.syms.push(sy);
                ref o.localSym.push("");
                k += 1;
            }
        }
        i += 1;
    }
    ""
}

fn isGlobalDef(view Sym s) : bool { s.bind != STB_LOCAL && s.shndx != SHN_UNDEF }

// definesWanted reports whether an unloaded member defines a symbol the
// program still needs.
fn definesWanted(view Linker l, view Obj o) : bool {
    var k = 0;
    while k < o.syms.len() {
        let s = o.syms[k];
        if isGlobalDef(s) && s.name != "" && l.wanted.get(s.name) == 1 && l.defIdx.get(s.name) < 0 { return true; }
        k += 1;
    }
    false
}

fn want(ref Linker l, view str name) {
    if l.defIdx.get(name) >= 0 || l.wanted.get(name) >= 0 { return; }
    ref l.wanted.put(name, 1);
    ref l.wantedNames.push(name);
}

// load takes an object into the link: its COMDAT groups, then its global
// definitions and the symbols it needs.
fn load(ref Linker l, int oi, view List<Input> ins) {
    l.objs[oi].loaded = true;
    let d = ins[l.objs[oi].input].data;
    let b = l.objs[oi].base;
    var i = 0;
    while i < l.objs[oi].secs.len() {
        let s = l.objs[oi].secs[i];
        if s.typ == SHT_GROUP && s.size >= 4 {
            let flags = rd32(d, b + s.off);
            var sig = "";
            if s.info < l.objs[oi].syms.len() { sig = l.objs[oi].syms[s.info].name; }
            if (flags & GRP_COMDAT) != 0 && sig != "" {
                if l.groups.get(sig) >= 0 {
                    var k = 4;
                    while k + 4 <= s.size {
                        let m = rd32(d, b + s.off + k);
                        if m < l.objs[oi].place.len() { l.objs[oi].place[m] = DISCARDED; }
                        k += 4;
                    }
                } else {
                    ref l.groups.put(sig, 1);
                }
            }
        }
        i += 1;
    }
    i = 0;
    while i < l.objs[oi].syms.len() {
        let s = l.objs[oi].syms[i];
        if s.bind == STB_LOCAL || s.name == "" {
            i += 1;
            continue;
        }
        if s.shndx == SHN_UNDEF {
            if s.bind != STB_WEAK { want(ref l, s.name); }
            i += 1;
            continue;
        }
        if s.shndx < l.objs[oi].place.len() && l.objs[oi].place[s.shndx] == DISCARDED {
            i += 1;
            continue;
        }
        let weak = s.bind == STB_WEAK;
        let common = s.shndx == SHN_COMMON;
        let have = l.defIdx.get(s.name);
        if have < 0 {
            ref l.defIdx.put(s.name, l.defs.len());
            ref l.defs.push(Def { obj: oi, sym: i, weak: weak, common: common });
        } else {
            let h = l.defs[have];
            if h.obj < 0 {
                if !weak && !common {
                    l.err = "duplicate symbol {s.name}: defined by the Bismuth program and by {l.objs[oi].name}";
                    return;
                }
            } else if h.common && common {
                // the larger tentative definition wins
                if s.size > l.objs[h.obj].syms[h.sym].size { l.defs[have] = Def { obj: oi, sym: i, weak: false, common: true }; }
            } else if (h.weak || h.common) && !weak && !common {
                l.defs[have] = Def { obj: oi, sym: i, weak: false, common: false };
            } else if !h.weak && !h.common && !weak && !common {
                l.err = "duplicate symbol {s.name}: defined by {l.objs[h.obj].name} and {l.objs[oi].name}";
                return;
            }
        }
        i += 1;
    }
}

// sectionKind is the Program section a linked object section goes to, or
// NO_PLACE for one left out; it sets err for one that cannot be linked.
fn sectionKind(view Obj o, int i, bool hasAbs, ref str err) : int {
    let s = o.secs[i];
    if (s.flags & SHF_ALLOC) == 0 { return NO_PLACE; }
    if s.typ == SHT_NOTE || s.typ == SHT_GROUP || s.typ == SHT_X86_64_UNWIND || s.name == ".eh_frame" || s.name.startsWith(".note") {
        return NO_PLACE;
    }
    if s.typ == SHT_INIT_ARRAY || s.typ == SHT_FINI_ARRAY || s.typ == SHT_PREINIT_ARRAY || s.name.startsWith(".ctors") || s.name.startsWith(".dtors") {
        if s.size > 0 { err = "{o.name}: static constructors and destructors ({s.name}) are not supported"; }
        return NO_PLACE;
    }
    if (s.flags & SHF_TLS) != 0 {
        if s.size > 0 { err = "{o.name}: thread-local variables ({s.name}) are not supported"; }
        return NO_PLACE;
    }
    if s.typ != SHT_PROGBITS && s.typ != SHT_NOBITS {
        err = "{o.name}: section {s.name} of type {s.typ} is not supported";
        return NO_PLACE;
    }
    if (s.flags & SHF_EXECINSTR) != 0 { return elf.TEXT; }
    if s.name == ".data.rel.ro" || s.name.startsWith(".data.rel.ro.") { return elf.RELRO; }
    if (s.flags & SHF_WRITE) != 0 {
        if s.typ == SHT_NOBITS { return elf.BSS; }
        return elf.DATA;
    }
    if s.typ == SHT_NOBITS { return elf.BSS; }
    if hasAbs { return elf.RELRO; }
    elf.RODATA
}

fn isAbs64(int machine, int t) : bool {
    if machine == EM_AARCH64 { return t == R_AARCH64_ABS64; }
    t == R_X86_64_64
}

fn pad(ref List<u8> b, int align) {
    if align <= 1 { return; }
    while b.len() % align != 0 { ref b.push(u8(0)); }
}

fn maxi(int a, int b) : int { if a > b { a } else { b } }

// uniqueName is a Program symbol name not taken yet, based on want.
fn uniqueName(ref Linker l, str want) : str {
    var n = want;
    var k = 2;
    while l.used.get(n) >= 0 {
        n = "{want}#{k}";
        k += 1;
    }
    ref l.used.put(n, 1);
    n
}

// place appends a linked section's contents to its Program section and
// names its start.
fn place(ref Linker l, ref elf.Program p, int oi, int i, int kind, view List<u8> d) {
    let s = l.objs[oi].secs[i];
    let align = maxi(s.align, 1);
    var off = 0;
    if kind == elf.TEXT {
        pad(ref p.text, align);
        if align > 16 && align > p.textAlign { p.textAlign = align; }
        off = p.text.len();
        var k = 0;
        while k < s.size {
            ref p.text.push(d[l.objs[oi].base + s.off + k]);
            k += 1;
        }
    } else if kind == elf.RODATA {
        pad(ref p.rodata, align);
        p.rodataAlign = maxi(p.rodataAlign, align);
        off = p.rodata.len();
        copyInto(ref p.rodata, d, l.objs[oi].base + s.off, s.size, s.typ == SHT_NOBITS);
    } else if kind == elf.RELRO {
        pad(ref p.relro, align);
        p.relroAlign = maxi(p.relroAlign, align);
        off = p.relro.len();
        copyInto(ref p.relro, d, l.objs[oi].base + s.off, s.size, s.typ == SHT_NOBITS);
    } else if kind == elf.DATA {
        pad(ref p.data, align);
        p.dataAlign = maxi(p.dataAlign, align);
        off = p.data.len();
        copyInto(ref p.data, d, l.objs[oi].base + s.off, s.size, s.typ == SHT_NOBITS);
    } else {
        p.bssSize = (p.bssSize + align - 1) / align * align;
        p.bssAlign = maxi(p.bssAlign, align);
        off = p.bssSize;
        p.bssSize += s.size;
    }
    l.objs[oi].place[i] = kind;
    l.objs[oi].placeOff[i] = off;
    let name = uniqueName(ref l, "{baseName(l.objs[oi].name)}({s.name})");
    l.objs[oi].secSym[i] = name;
    ref p.addSymbol(name, kind, off, s.size, false, false);
}

fn copyInto(ref List<u8> to, view List<u8> d, int o, int n, bool zero) {
    var k = 0;
    while k < n {
        if zero { ref to.push(u8(0)); } else { ref to.push(d[o + k]); }
        k += 1;
    }
}

// Target is what a relocation refers to: a Program symbol and the addend
// to add to its address, or an import.
struct Target {
    str sym;
    int addend;
    bool defined;
    bool weak;
}

// target resolves relocation symbol si of object oi.
fn target(ref Linker l, ref elf.Program p, int oi, int si, int addend, bool got) : Target {
    if si >= l.objs[oi].syms.len() {
        l.err = "{l.objs[oi].name}: relocation against symbol {si}, which does not exist";
        return Target { sym: "", addend: 0, defined: false, weak: false };
    }
    let s = l.objs[oi].syms[si];
    if s.bind == STB_LOCAL {
        if s.shndx == SHN_UNDEF || s.shndx == SHN_ABS || s.shndx >= l.objs[oi].place.len() {
            l.err = "{l.objs[oi].name}: relocation against local symbol {s.name} of section {s.shndx}";
            return Target { sym: "", addend: 0, defined: false, weak: false };
        }
        let pl = l.objs[oi].place[s.shndx];
        if pl < 0 {
            l.err = "{l.objs[oi].name}: relocation against {s.name} in section {l.objs[oi].secs[s.shndx].name}, which is not linked";
            return Target { sym: "", addend: 0, defined: false, weak: false };
        }
        if s.typ == STT_TLS {
            l.err = "{l.objs[oi].name}: thread-local variable {s.name} is not supported";
            return Target { sym: "", addend: 0, defined: false, weak: false };
        }
        if !got || s.value == 0 {
            return Target { sym: l.objs[oi].secSym[s.shndx], addend: s.value + addend, defined: true, weak: false };
        }
        // a GOT slot holds the symbol's own address: name it
        if l.objs[oi].localSym[si] == "" {
            let name = uniqueName(ref l, "{s.name}@{baseName(l.objs[oi].name)}");
            l.objs[oi].localSym[si] = name;
            ref p.addSymbol(name, pl, l.objs[oi].placeOff[s.shndx] + s.value, s.size, s.typ == STT_FUNC, false);
        }
        return Target { sym: l.objs[oi].localSym[si], addend: addend, defined: true, weak: false };
    }
    let di = l.defIdx.get(s.name);
    if di >= 0 { return Target { sym: s.name, addend: addend, defined: true, weak: false }; }
    Target { sym: s.name, addend: addend, defined: false, weak: s.bind == STB_WEAK }
}

// stub returns the PLT stub for calls to an imported function, making it
// on first use: x86-64 jmp *GOT(sym)(%rip); AArch64 adrp x16, GOT(sym);
// ldr x17, [x16, :lo12:GOT(sym)]; br x17.
fn stub(ref Linker l, ref elf.Program p, view str sym) : str {
    let have = l.stubIdx.get(sym);
    let name = "{sym}@plt";
    if have >= 0 { return name; }
    ref l.stubIdx.put(sym, 1);
    pad(ref p.text, 16);
    let off = p.text.len();
    if l.machine == EM_AARCH64 {
        for w in [2415919120, 4181721617, 3592356384] {
            ref p.text.push(u8(w & 255));
            ref p.text.push(u8((w >> 8) & 255));
            ref p.text.push(u8((w >> 16) & 255));
            ref p.text.push(u8((w >> 24) & 255));
        }
        ref p.textRelocs.push(x86.Reloc { off: off, kind: arm64.REL_GOT_PAGE, sym: sym, addend: 0 });
        ref p.textRelocs.push(x86.Reloc { off: off + 4, kind: arm64.REL_GOT_LO12, sym: sym, addend: 0 });
    } else {
        for x in [255, 37, 0, 0, 0, 0] { ref p.text.push(u8(x)); }
        ref p.textRelocs.push(x86.Reloc { off: off + 2, kind: x86.REL_GOTPC32, sym: sym, addend: -4 });
    }
    ref l.used.put(name, 1);
    ref p.addSymbol(name, elf.TEXT, off, p.text.len() - off, true, false);
    name
}

// isLibgcc reports whether a symbol is one of the helpers C compilers
// call in their static runtime library (libgcc.a, compiler-rt): outline
// atomics, 128-bit and soft-float arithmetic. No shared library a program
// links defines them, so a reference would fail when it starts.
fn isLibgcc(view str s) : bool {
    if s.startsWith("__aarch64_") { return true; }
    for h in ["__divti3", "__udivti3", "__modti3", "__umodti3", "__udivmodti4", "__muloti4", "__multi3", "__popcountdi2",
            "__popcountsi2", "__clzdi2", "__ctzdi2", "__ashlti3", "__ashrti3", "__lshrti3", "__fixunsdfti", "__fixdfti",
            "__floattidf", "__floatuntidf", "__extendhfsf2", "__truncsfhf2", "__addtf3", "__multf3", "__divtf3", "__subtf3",
            "__extenddftf2", "__trunctfdf2", "__fixtfsi", "__floatsitf", "__cpu_indicator_init", "__cpu_model"] {
        if s == h { return true; }
    }
    false
}

fn relocName(int machine, int t) : str {
    if machine == EM_AARCH64 { return "R_AARCH64 type {t}"; }
    "R_X86_64 type {t}"
}

// relocate turns the relocations of linked section si of object oi into
// the Program's.
fn relocate(ref Linker l, ref elf.Program p, int oi, int rs, view List<u8> d) {
    let r = l.objs[oi].secs[rs];
    let si = r.info;
    let kind = l.objs[oi].place[si];
    let base = l.objs[oi].placeOff[si];
    let secName = l.objs[oi].secs[si].name;
    let a64 = l.machine == EM_AARCH64;
    let n = r.size / 24;
    var k = 0;
    while k < n {
        let e = l.objs[oi].base + r.off + k * 24;
        let off = rd64(d, e);
        let info = rd64(d, e + 8);
        let t = info & 4294967295;
        let symi = (info >> 32) & 4294967295;
        let addend = rd64(d, e + 16);
        k += 1;
        if (!a64 && t == R_X86_64_NONE) || (a64 && t == R_AARCH64_NONE) { continue; }
        if off < 0 || off >= l.objs[oi].secs[si].size {
            l.err = "{l.objs[oi].name}: relocation at {off} outside {secName}";
            return;
        }
        let at = base + off;
        let got = (!a64 && (t == R_X86_64_GOTPCREL || t == R_X86_64_GOTPCRELX || t == R_X86_64_REX_GOTPCRELX)) ||
            (a64 && (t == R_AARCH64_ADR_GOT_PAGE || t == R_AARCH64_LD64_GOT_LO12_NC));
        let tg = target(ref l, ref p, oi, symi, addend, got);
        if l.err != "" { return; }
        if !tg.defined && tg.weak { ref p.weakImports.put(tg.sym, 1); }
        let where = "{l.objs[oi].name}({secName}+{off})";
        if !tg.defined && !tg.weak && isLibgcc(tg.sym) {
            l.err = "{where}: {tg.sym} is a helper in the C compiler's runtime library (libgcc or compiler-rt), which bic does not link; on arm64 build with -mno-outline-atomics";
            return;
        }
        if kind == elf.TEXT {
            if !a64 {
                if t == R_X86_64_PC32 || t == R_X86_64_PLT32 {
                    var sym = tg.sym;
                    if !tg.defined {
                        if t == R_X86_64_PC32 {
                            l.err = "{where}: PC-relative reference to {tg.sym}, which a shared library defines; build it with -fPIC";
                            return;
                        }
                        sym = stub(ref l, ref p, tg.sym);
                    }
                    ref p.textRelocs.push(x86.Reloc { off: at, kind: x86.REL_PC32, sym: sym, addend: tg.addend });
                } else if got {
                    ref p.textRelocs.push(x86.Reloc { off: at, kind: x86.REL_GOTPC32, sym: tg.sym, addend: tg.addend });
                } else if t == R_X86_64_64 || t == R_X86_64_32 || t == R_X86_64_32S {
                    l.err = "{where}: absolute address of {tg.sym} in code; the executable is position independent: build it with -fPIC";
                    return;
                } else {
                    l.err = "{where}: relocation {relocName(l.machine, t)} against {tg.sym} is not supported";
                    return;
                }
                continue;
            }
            var ak = -1;
            if t == R_AARCH64_ADR_PREL_PG_HI21 || t == R_AARCH64_ADR_PREL_PG_HI21_NC { ak = arm64.REL_ADR_PAGE; }
            else if t == R_AARCH64_ADD_ABS_LO12_NC { ak = arm64.REL_ADD_LO12; }
            else if t == R_AARCH64_LDST8_ABS_LO12_NC || t == R_AARCH64_LDST16_ABS_LO12_NC || t == R_AARCH64_LDST32_ABS_LO12_NC ||
                t == R_AARCH64_LDST64_ABS_LO12_NC || t == R_AARCH64_LDST128_ABS_LO12_NC { ak = arm64.REL_LDST_LO12; }
            else if t == R_AARCH64_CALL26 || t == R_AARCH64_JUMP26 { ak = arm64.REL_CALL26; }
            else if t == R_AARCH64_ADR_GOT_PAGE { ak = arm64.REL_GOT_PAGE; }
            else if t == R_AARCH64_LD64_GOT_LO12_NC { ak = arm64.REL_GOT_LO12; }
            else if t == R_AARCH64_CONDBR19 { ak = arm64.REL_CONDBR19; }
            else if t == R_AARCH64_TSTBR14 { ak = arm64.REL_TSTBR14; }
            else if t == R_AARCH64_ADR_PREL_LO21 { ak = arm64.REL_ADR_LO21; }
            if ak < 0 {
                if t >= 263 && t <= 270 || t == R_AARCH64_ABS64 {
                    l.err = "{where}: absolute address of {tg.sym} in code; the executable is position independent: build it with -fPIC";
                } else {
                    l.err = "{where}: relocation {relocName(l.machine, t)} against {tg.sym} is not supported";
                }
                return;
            }
            var sym = tg.sym;
            if !tg.defined && !got {
                if ak != arm64.REL_CALL26 {
                    l.err = "{where}: PC-relative reference to {tg.sym}, which a shared library defines; build it with -fPIC";
                    return;
                }
                sym = stub(ref l, ref p, tg.sym);
            }
            ref p.textRelocs.push(x86.Reloc { off: at, kind: ak, sym: sym, addend: tg.addend });
            continue;
        }
        // data
        if isAbs64(l.machine, t) {
            if kind != elf.RELRO && kind != elf.DATA {
                l.err = "{where}: absolute address in {secName}, which cannot be relocated";
                return;
            }
            ref p.addDataReloc(kind, at, tg.sym, tg.addend);
            continue;
        }
        var xk = -1;
        if (!a64 && t == R_X86_64_PC32) || (a64 && t == R_AARCH64_PREL32) { xk = elf.XR_PC32; }
        else if (!a64 && t == R_X86_64_PC64) || (a64 && t == R_AARCH64_PREL64) { xk = elf.XR_PC64; }
        if xk < 0 {
            l.err = "{where}: relocation {relocName(l.machine, t)} against {tg.sym} in data is not supported";
            return;
        }
        if kind == elf.BSS {
            l.err = "{where}: relocation in zero-filled section {secName}";
            return;
        }
        if !tg.defined {
            l.err = "{where}: PC-relative reference to {tg.sym}, which a shared library defines";
            return;
        }
        ref p.addXReloc(kind, at, xk, tg.sym, tg.addend);
    }
}

// link merges the objects and archives into p (whose arch says which
// machine they must be for); it returns "" or the error.
fn link(ref elf.Program p, view List<Input> ins) : str {
    var l = Linker {
        machine: if p.arch == elf.ARM64 { EM_AARCH64 } else { EM_X86_64 }, objs: List<Obj>(), defIdx: util.StrMap.new(), defs: List<Def>(),
        wanted: util.StrMap.new(), wantedNames: List<str>(), groups: util.StrMap.new(), used: util.StrMap.new(), stubIdx: util.StrMap.new(), err: "",
    };
    // Bismuth's definitions, and the names its code imports
    for n in p.symName {
        ref l.used.put(n, 1);
        if l.defIdx.get(n) < 0 {
            ref l.defIdx.put(n, l.defs.len());
            ref l.defs.push(Def { obj: -1, sym: -1, weak: false, common: false });
        }
    }
    for r in p.textRelocs { want(ref l, r.sym); }
    for s in p.drSym { want(ref l, s); }

    // the objects, and the archives' members
    var i = 0;
    while i < ins.len() {
        let d = ins[i].data;
        if isArchive(d) {
            members(ref l, d, i, ins[i].name);
        } else if isThinArchive(d) {
            return "{ins[i].name}: thin archives are not supported; make a regular one (ar rcs)";
        } else if isElf(d, 0) {
            ref l.objs.push(newObj(ins[i].name, i, 0, d.len(), ins[i].lazy));
        } else {
            return "{ins[i].name}: not an ELF object or archive";
        }
        if l.err != "" { return l.err; }
        i += 1;
    }
    i = 0;
    while i < l.objs.len() {
        let e = parseObj(ref l.objs[i], ins[l.objs[i].input].data, l.machine);
        if e != "" { return e; }
        i += 1;
    }
    i = 0;
    while i < l.objs.len() {
        if !l.objs[i].lazy {
            load(ref l, i, ins);
            if l.err != "" { return l.err; }
        }
        i += 1;
    }
    // members, while one defines a symbol still needed
    var more = true;
    while more {
        more = false;
        i = 0;
        while i < l.objs.len() {
            if !l.objs[i].loaded && definesWanted(l, l.objs[i]) {
                load(ref l, i, ins);
                if l.err != "" { return l.err; }
                more = true;
            }
            i += 1;
        }
    }

    // sections
    i = 0;
    while i < l.objs.len() {
        if !l.objs[i].loaded {
            i += 1;
            continue;
        }
        let d = ins[l.objs[i].input].data;
        // which sections hold absolute pointers
        var hasAbs = util.bools(l.objs[i].secs.len(), false);
        var k = 0;
        while k < l.objs[i].secs.len() {
            let r = l.objs[i].secs[k];
            if r.typ == SHT_REL { return "{l.objs[i].name}: REL relocations ({r.name}) are not supported (only RELA)"; }
            if r.typ == SHT_RELA && r.info < hasAbs.len() {
                var j = 0;
                while j < r.size / 24 {
                    let t = rd64(d, l.objs[i].base + r.off + j * 24 + 8) & 4294967295;
                    if isAbs64(l.machine, t) { hasAbs[r.info] = true; }
                    j += 1;
                }
            }
            k += 1;
        }
        k = 0;
        while k < l.objs[i].secs.len() {
            if l.objs[i].place[k] != DISCARDED {
                var err = "";
                let kind = sectionKind(l.objs[i], k, hasAbs[k], ref err);
                if err != "" { return err; }
                if kind != NO_PLACE { place(ref l, ref p, i, k, kind, d); }
            }
            k += 1;
        }
        i += 1;
    }

    // global symbols: the objects' definitions, tentative ones in bss
    i = 0;
    while i < l.defs.len() {
        let df = l.defs[i];
        if df.obj < 0 {
            i += 1;
            continue;
        }
        let s = l.objs[df.obj].syms[df.sym];
        if s.typ == STT_GNU_IFUNC { return "{l.objs[df.obj].name}: {s.name} is an indirect function (STT_GNU_IFUNC), which is not supported"; }
        if s.typ == STT_TLS { return "{l.objs[df.obj].name}: thread-local variable {s.name} is not supported"; }
        if df.common {
            let align = maxi(s.value, 1);
            p.bssSize = (p.bssSize + align - 1) / align * align;
            p.bssAlign = maxi(p.bssAlign, align);
            ref p.addSymbol(s.name, elf.BSS, p.bssSize, s.size, false, false);
            p.bssSize += s.size;
        } else {
            let pl = if s.shndx < l.objs[df.obj].place.len() { l.objs[df.obj].place[s.shndx] } else { NO_PLACE };
            if pl < 0 {
                // an absolute symbol, or one in a section left out (a
                // note): not linked; a reference to it is an import
                ref l.defIdx.put(s.name, -1);
                i += 1;
                continue;
            }
            ref p.addSymbol(s.name, pl, l.objs[df.obj].placeOff[s.shndx] + s.value, s.size, s.typ == STT_FUNC, false);
        }
        ref l.used.put(s.name, 1);
        i += 1;
    }

    // relocations
    i = 0;
    while i < l.objs.len() {
        if !l.objs[i].loaded {
            i += 1;
            continue;
        }
        let d = ins[l.objs[i].input].data;
        var k = 0;
        while k < l.objs[i].secs.len() {
            let r = l.objs[i].secs[k];
            if r.typ == SHT_RELA && r.info < l.objs[i].secs.len() && l.objs[i].place[r.info] >= 0 {
                relocate(ref l, ref p, i, k, d);
                if l.err != "" { return l.err; }
            }
            k += 1;
        }
        i += 1;
    }
    ""
}
