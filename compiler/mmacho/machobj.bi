// machobj: links static C code into a macOS executable. It reads Mach-O
// relocatable objects (MH_OBJECT, .o) and ar archives (.a) of them, for
// x86-64 and arm64, and merges them into the elf.Program bic made of the
// Bismuth code before macho.link lays out the image (melf/objlink.bi does
// the same with ELF objects for Linux):
//
//   - archives: BSD (#1/<n> long names, __.SYMDEF and __.SYMDEF SORTED
//     symbol tables, and their 64-bit forms) and GNU ones; a member is
//     taken when the archive's symbol table (or, without one, the
//     member's own symbols) says it defines a symbol still undefined
//   - sections: code (__TEXT,__text and any section of instructions) goes
//     to text; __TEXT's other sections (__const, __cstring, __literal4,
//     __literal8, __literal16) to rodata, or relro when one holds absolute
//     pointers; __DATA,__const and __DATA_CONST to relro; other data to
//     data; zero-fill sections (__bss, __common) to bss. Debug sections,
//     __LLVM and the unwind tables (__LD,__compact_unwind,
//     __TEXT,__eh_frame) are left out: the writer emits no unwind info, so
//     no C++ exception crosses C frames, and debuggers and crash reports
//     see no unwind info for them
//   - symbols: C's names carry a leading underscore, Bismuth's do not; a
//     Mach-O name _foo is the Program's foo. Bismuth's, the objects' and
//     libSystem's resolve against each other: weak definitions (N_WEAK_DEF,
//     C++ inline functions) yield to strong ones, common symbols take the
//     largest size, and what nothing defines is imported from libSystem
//     (weakly for N_WEAK_REF), which macho.link binds
//   - relocations: arm64 ARM64_RELOC_UNSIGNED, BRANCH26, PAGE21, PAGEOFF12
//     (ADD or a load/store, scaled by its size), GOT_LOAD_PAGE21/PAGEOFF12
//     (through macho.link's GOT, rebased for a symbol defined here and
//     bound for an import), POINTER_TO_GOT, SUBTRACTOR and ADDEND; x86-64
//     X86_64_RELOC_UNSIGNED, SIGNED (and _1, _2, _4), BRANCH, GOT_LOAD
//     (relaxed to lea for a symbol defined here), GOT and SUBTRACTOR.
//     A call to an imported function goes through a stub that jumps
//     through its GOT slot
//
// Thread-local variables (__thread_vars) and static constructors
// (__mod_init_func) are not supported and are errors, as on Linux.

import util;
import mx86.x86;
import marm64.arm64;
import melf.elf;
import melf.objlink as eobj;

const MH_MAGIC_64 = 4277009103;
const MH_CIGAM_FAT = 3405691582;
const MH_OBJECT = 1;
const CPU_X86_64 = 16777223;
const CPU_ARM64 = 16777228;

const LC_SEGMENT = 1;
const LC_SYMTAB = 2;
const LC_SEGMENT_64 = 25;

// section types (flags & 255) and attributes
const S_ZEROFILL = 1;
const S_NON_LAZY_SYMBOL_POINTERS = 6;
const S_LAZY_SYMBOL_POINTERS = 7;
const S_SYMBOL_STUBS = 8;
const S_MOD_INIT_FUNC_POINTERS = 9;
const S_MOD_TERM_FUNC_POINTERS = 10;
const S_GB_ZEROFILL = 12;
const S_INTERPOSING = 13;
const S_DTRACE_DOF = 15;
const S_LAZY_DYLIB_SYMBOL_POINTERS = 16;
const S_THREAD_LOCAL_REGULAR = 17;
const S_THREAD_LOCAL_INIT_FUNCTION_POINTERS = 21;
const S_INIT_FUNC_OFFSETS = 22;
const S_ATTR_PURE_INSTRUCTIONS = 2147483648;
const S_ATTR_DEBUG = 33554432;
const S_ATTR_SOME_INSTRUCTIONS = 1024;

// nlist n_type and n_desc bits
const N_STAB = 224;
const N_TYPE = 14;
const N_EXT = 1;
const N_UNDF = 0;
const N_ABS = 2;
const N_INDR = 10;
const N_SECT = 14;
const N_WEAK_REF = 64;
const N_WEAK_DEF = 128;

// x86-64 relocation types
const X86_64_RELOC_UNSIGNED = 0;
const X86_64_RELOC_SIGNED = 1;
const X86_64_RELOC_BRANCH = 2;
const X86_64_RELOC_GOT_LOAD = 3;
const X86_64_RELOC_GOT = 4;
const X86_64_RELOC_SUBTRACTOR = 5;
const X86_64_RELOC_SIGNED_1 = 6;
const X86_64_RELOC_SIGNED_2 = 7;
const X86_64_RELOC_SIGNED_4 = 8;
const X86_64_RELOC_TLV = 9;

// arm64 relocation types
const ARM64_RELOC_UNSIGNED = 0;
const ARM64_RELOC_SUBTRACTOR = 1;
const ARM64_RELOC_BRANCH26 = 2;
const ARM64_RELOC_PAGE21 = 3;
const ARM64_RELOC_PAGEOFF12 = 4;
const ARM64_RELOC_GOT_LOAD_PAGE21 = 5;
const ARM64_RELOC_GOT_LOAD_PAGEOFF12 = 6;
const ARM64_RELOC_POINTER_TO_GOT = 7;
const ARM64_RELOC_TLVP_LOAD_PAGE21 = 8;
const ARM64_RELOC_TLVP_LOAD_PAGEOFF12 = 9;
const ARM64_RELOC_ADDEND = 10;
const ARM64_RELOC_AUTHENTICATED_POINTER = 11;

const NO_PLACE = -1;

struct Sec {
    str seg;
    str name;
    int addr;
    int size;
    int off;
    int align;
    int reloff;
    int nreloc;
    int flags;
}

struct Sym {
    str name;
    int typ;
    int sect;    // 1-based section ordinal (N_SECT)
    int desc;
    int value;
}

// Obj is a relocatable object: a file, or a member of an archive.
struct Obj {
    str name;
    int input;        // its bytes are inputs[input].data[base:base+size]
    int base;
    int size;
    int header;       // an archive member's header offset, else -1
    bool lazy;
    bool loaded;
    List<Sec> secs;
    List<Sym> syms;
    // provides are the symbols (Program names) that make a lazy object
    // be loaded: its archive's symbol table's, or its own global ones
    List<str> provides;
    bool indexed;
    // per section: the Program section it went to (NO_PLACE: not linked),
    // its offset there and the Program symbol naming its start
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
    bool a64;
    List<Obj> objs;
    util.StrMap defIdx;      // name -> defs index
    List<Def> defs;
    util.StrMap wanted;      // names referenced (not weakly) and not yet defined
    util.StrMap used;        // Program symbol names
    util.StrMap progIdx;     // Program symbol -> its index in p.symName
    util.StrMap stubIdx;     // imported function -> its stub
    util.StrMap slotIdx;     // symbol+addend -> its pointer slot (POINTER_TO_GOT)
    str err;
}

// Target is what a relocation refers to: a Program symbol and the addend
// to add to its address, or an import.
struct Target {
    str sym;
    int addend;
    bool defined;
    bool weak;
}

fn noTarget() : Target { Target { sym: "", addend: 0, defined: false, weak: false } }

fn rd32(view List<u8> d, int o) : int { eobj.rd32(d, o) }
fn rd64(view List<u8> d, int o) : int { eobj.rd64(d, o) }
fn rdBE32(view List<u8> d, int o) : int { (int(d[o]) << 24) | (int(d[o + 1]) << 16) | (int(d[o + 2]) << 8) | int(d[o + 3]) }
fn rdBE64(view List<u8> d, int o) : int { (rdBE32(d, o) << 32) | rdBE32(d, o + 4) }
fn sext(int v, int bits) : int { (v << (64 - bits)) >> (64 - bits) }

fn isMachO(view List<u8> d, int o) : bool { d.len() >= o + 32 && rd32(d, o) == MH_MAGIC_64 }
fn isFat(view List<u8> d) : bool { d.len() >= 8 && rdBE32(d, 0) == MH_CIGAM_FAT }
fn isBitcode(view List<u8> d, int o) : bool {
    d.len() >= o + 4 && ((d[o] == u8(66) && d[o + 1] == u8(67) && d[o + 2] == u8(192) && d[o + 3] == u8(222)) || rd32(d, o) == 186106078)
}

// progName is the Program's name of a Mach-O symbol: without C's leading
// underscore.
fn progName(view str n) : str {
    if n.startsWith("_") { return n.sub(1, n.len()); }
    "{n}"
}

fn newObj(str name, int input, int base, int size, int header, bool lazy) : Obj {
    Obj {
        name: name, input: input, base: base, size: size, header: header, lazy: lazy, loaded: false, secs: List<Sec>(), syms: List<Sym>(),
        provides: List<str>(), indexed: false, place: List<int>(), placeOff: List<int>(), secSym: List<str>(), localSym: List<str>(),
    }
}

// Index is an archive's symbol table: symbol (Program name) and the
// header offset of the member defining it.
struct Index {
    List<str> names;
    List<int> offs;
}

// readSymdef reads a BSD symbol table (__.SYMDEF, __.SYMDEF SORTED, or
// the _64 forms with 64-bit fields) at d[o:o+n]: the size of the ranlib
// array, the array of (string offset, member header offset), the size of
// the strings and the strings.
fn readSymdef(view List<u8> d, int o, int n, bool wide, ref Index ix) : bool {
    let w = if wide { 8 } else { 4 };
    if n < w { return false; }
    let asize = if wide { rd64(d, o) } else { rd32(d, o) };
    let entry = 2 * w;
    if asize < 0 || asize % entry != 0 || w + asize + w > n { return false; }
    let strBase = o + w + asize + w;
    let strSize = if wide { rd64(d, o + w + asize) } else { rd32(d, o + w + asize) };
    if strSize < 0 || strBase + strSize > o + n { return false; }
    var k = 0;
    while k < asize / entry {
        let e = o + w + k * entry;
        let sx = if wide { rd64(d, e) } else { rd32(d, e) };
        let mo = if wide { rd64(d, e + w) } else { rd32(d, e + w) };
        if sx < 0 || sx >= strSize { return false; }
        ref ix.names.push(progName(eobj.cstrAt(d, strBase + sx, strBase + strSize)));
        ref ix.offs.push(mo);
        k += 1;
    }
    true
}

// readGnuSymtab reads a GNU archive's symbol table ("/" or "/SYM64/"):
// a big-endian count, the member header offsets, then the names.
fn readGnuSymtab(view List<u8> d, int o, int n, bool wide, ref Index ix) : bool {
    let w = if wide { 8 } else { 4 };
    if n < w { return false; }
    let cnt = if wide { rdBE64(d, o) } else { rdBE32(d, o) };
    if cnt < 0 || w + cnt * w > n { return false; }
    var s = o + w + cnt * w;
    var k = 0;
    while k < cnt {
        let mo = if wide { rdBE64(d, o + w + k * w) } else { rdBE32(d, o + w + k * w) };
        var e = s;
        while e < o + n && d[e] != u8(0) { e += 1; }
        ref ix.names.push(progName(eobj.cstrAt(d, s, e)));
        ref ix.offs.push(mo);
        s = e + 1;
        k += 1;
    }
    true
}

// members lists an archive's objects and reads its symbol table.
fn members(ref Linker l, view List<u8> d, int input, view str aname) {
    var longNames = 0;
    var longEnd = 0;
    var ix = Index { names: List<str>(), offs: List<int>() };
    var hasIndex = false;
    let first = l.objs.len();
    var o = 8;
    while o + 60 <= d.len() {
        let name0 = eobj.fieldStr(d, o, 16);
        let size = eobj.parseDec(eobj.fieldStr(d, o + 48, 10));
        if size < 0 || o + 60 + size > d.len() {
            l.err = "{aname}: malformed archive member header at {o}";
            return;
        }
        var start = o + 60;
        var n = size;
        var name = name0;
        if name0.startsWith("#1/") {
            // BSD: the name is the first bytes of the data, NUL-padded
            let k = eobj.parseDec(name0.sub(3, name0.len()));
            if k < 0 || k > size {
                l.err = "{aname}: malformed archive member name at {o}";
                return;
            }
            name = eobj.cstrAt(d, start, start + k);
            start += k;
            n -= k;
        } else if name0 == "//" {
            longNames = start;
            longEnd = start + size;
            name = "";
        } else if name0 == "/" || name0 == "/SYM64/" {
            if !readGnuSymtab(d, start, n, name0 == "/SYM64/", ref ix) {
                l.err = "{aname}: malformed archive symbol table";
                return;
            }
            hasIndex = true;
            name = "";
        } else if name0.startsWith("/") {
            // GNU: an offset into the long names, ending with "/\n"
            let k = eobj.parseDec(name0.sub(1, name0.len()));
            if k < 0 || longNames == 0 || longNames + k >= longEnd {
                l.err = "{aname}: bad long member name {name0}";
                return;
            }
            var e = longNames + k;
            while e < longEnd && d[e] != u8(10) { e += 1; }
            name = eobj.cstrAt(d, longNames + k, e);
            if name.endsWith("/") { name = name.sub(0, name.len() - 1); }
        } else if name0.endsWith("/") {
            name = name0.sub(0, name0.len() - 1);
        }
        if name == "__.SYMDEF" || name == "__.SYMDEF SORTED" || name == "__.SYMDEF_64" || name == "__.SYMDEF_64 SORTED" {
            if !readSymdef(d, start, n, name.startsWith("__.SYMDEF_64"), ref ix) {
                l.err = "{aname}: malformed archive symbol table ({name})";
                return;
            }
            hasIndex = true;
        } else if name != "" {
            if isMachO(d, start) {
                ref l.objs.push(newObj("{aname}({name})", input, start, n, o, true));
            } else if isBitcode(d, start) {
                l.err = "{aname}({name}): LLVM bitcode, not a Mach-O object (built with -flto? build without link-time optimization)";
                return;
            } else if eobj.isElf(d, start) {
                l.err = "{aname}({name}): an ELF object, which links into Linux executables; build it for macOS";
                return;
            } else if !name.endsWith(".def") && !name.startsWith("__.") {
                l.err = "{aname}({name}): not a Mach-O object";
                return;
            }
        }
        o = start + n;
        if (o & 1) != 0 { o += 1; }
    }
    if !hasIndex { return; }
    // the symbol table names each member by its header's offset
    var at = util.IntMap.new();
    var i = first;
    while i < l.objs.len() {
        ref at.put(l.objs[i].header, i);
        l.objs[i].indexed = true;
        i += 1;
    }
    i = 0;
    while i < ix.names.len() {
        let m = at.get(ix.offs[i]);
        if m < 0 {
            l.err = "{aname}: the symbol table names a member at {ix.offs[i]}, which is not one (run ranlib on it)";
            return;
        }
        ref l.objs[m].provides.push(ix.names[i]);
        i += 1;
    }
}

// parseObj reads an object's sections and symbols.
fn parseObj(ref Obj o, view List<u8> d, bool a64) : str {
    let b = o.base;
    if !isMachO(d, b) { return "{o.name}: not a 64-bit Mach-O object"; }
    let cpu = rd32(d, b + 4);
    let want = if a64 { CPU_ARM64 } else { CPU_X86_64 };
    if cpu != want {
        let wn = if a64 { "arm64" } else { "x86-64" };
        let hn = if cpu == CPU_ARM64 { "arm64" } else if cpu == CPU_X86_64 { "x86-64" } else { "CPU type {cpu}" };
        return "{o.name}: {hn} code, but the executable is {wn}";
    }
    if rd32(d, b + 12) != MH_OBJECT { return "{o.name}: not a relocatable object (Mach-O file type {rd32(d, b + 12)})"; }
    let ncmds = rd32(d, b + 16);
    let sizeofcmds = rd32(d, b + 20);
    if 32 + sizeofcmds > o.size { return "{o.name}: load commands out of bounds"; }
    var c = b + 32;
    var symoff = 0;
    var nsyms = 0;
    var stroff = 0;
    var strsize = 0;
    var k = 0;
    while k < ncmds {
        if c + 8 > b + 32 + sizeofcmds { return "{o.name}: load command {k} out of bounds"; }
        let cmd = rd32(d, c);
        let size = rd32(d, c + 4);
        if size < 8 || c + size > b + 32 + sizeofcmds { return "{o.name}: load command {k} out of bounds"; }
        if cmd == LC_SEGMENT { return "{o.name}: a 32-bit Mach-O object"; }
        if cmd == LC_SEGMENT_64 {
            let ns = rd32(d, c + 64);
            if 72 + ns * 80 > size { return "{o.name}: sections out of bounds"; }
            var i = 0;
            while i < ns {
                let h = c + 72 + i * 80;
                let s = Sec {
                    name: eobj.cstrAt(d, h, h + 16), seg: eobj.cstrAt(d, h + 16, h + 32), addr: rd64(d, h + 32), size: rd64(d, h + 40),
                    off: rd32(d, h + 48), align: 1 << (rd32(d, h + 52) & 31), reloff: rd32(d, h + 56), nreloc: rd32(d, h + 60), flags: rd32(d, h + 64),
                };
                let zf = (s.flags & 255) == S_ZEROFILL || (s.flags & 255) == S_GB_ZEROFILL;
                if !zf && s.size > 0 && (s.size < 0 || s.off + s.size > o.size) { return "{o.name}: section {s.seg},{s.name} out of bounds"; }
                if s.nreloc > 0 && s.reloff + s.nreloc * 8 > o.size { return "{o.name}: relocations of {s.seg},{s.name} out of bounds"; }
                ref o.secs.push(s);
                ref o.place.push(NO_PLACE);
                ref o.placeOff.push(0);
                ref o.secSym.push("");
                i += 1;
            }
        } else if cmd == LC_SYMTAB {
            symoff = rd32(d, c + 8);
            nsyms = rd32(d, c + 12);
            stroff = rd32(d, c + 16);
            strsize = rd32(d, c + 20);
        }
        c += size;
        k += 1;
    }
    if nsyms > 0 && (symoff + nsyms * 16 > o.size || stroff + strsize > o.size) { return "{o.name}: symbol table out of bounds"; }
    k = 0;
    while k < nsyms {
        let e = b + symoff + k * 16;
        let sx = rd32(d, e);
        let s = Sym {
            name: if sx > 0 && sx < strsize { eobj.cstrAt(d, b + stroff + sx, b + stroff + strsize) } else { "" },
            typ: int(d[e + 4]), sect: int(d[e + 5]), desc: int(d[e + 6]) | (int(d[e + 7]) << 8), value: rd64(d, e + 8),
        };
        if (s.typ & N_STAB) == 0 && (s.typ & N_TYPE) == N_SECT && (s.sect < 1 || s.sect > o.secs.len()) {
            return "{o.name}: symbol {s.name} in section {s.sect}, which does not exist";
        }
        ref o.syms.push(s);
        ref o.localSym.push("");
        k += 1;
    }
    if !o.indexed {
        for s in o.syms {
            if isGlobal(s) && (s.typ & N_TYPE) != N_UNDF { ref o.provides.push(progName(s.name)); }
        }
    }
    ""
}

fn isStab(view Sym s) : bool { (s.typ & N_STAB) != 0 }
fn isGlobal(view Sym s) : bool { !isStab(s) && (s.typ & N_EXT) != 0 }

// definesWanted reports whether an unloaded object defines a symbol the
// program still needs.
fn definesWanted(view Linker l, view Obj o) : bool {
    for n in o.provides {
        if l.wanted.get(n) == 1 && l.defIdx.get(n) < 0 { return true; }
    }
    false
}

fn want(ref Linker l, view str name) {
    if l.defIdx.get(name) >= 0 || l.wanted.get(name) >= 0 { return; }
    ref l.wanted.put(name, 1);
}

// load takes an object into the link: its global definitions and the
// symbols it needs.
fn load(ref Linker l, int oi) {
    l.objs[oi].loaded = true;
    var i = 0;
    while i < l.objs[oi].syms.len() {
        let s = l.objs[oi].syms[i];
        if !isGlobal(s) || s.name == "" {
            i += 1;
            continue;
        }
        let n = progName(s.name);
        let ty = s.typ & N_TYPE;
        if ty == N_INDR {
            l.err = "{l.objs[oi].name}: {s.name} is an indirect symbol (N_INDR), which is not supported";
            return;
        }
        if ty == N_UNDF && s.value == 0 {
            if (s.desc & N_WEAK_REF) == 0 { want(ref l, n); }
            i += 1;
            continue;
        }
        let weak = (s.desc & N_WEAK_DEF) != 0;
        let common = ty == N_UNDF;
        let have = l.defIdx.get(n);
        if have < 0 {
            ref l.defIdx.put(n, l.defs.len());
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
                if s.value > l.objs[h.obj].syms[h.sym].value { l.defs[have] = Def { obj: oi, sym: i, weak: false, common: true }; }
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
    let t = s.flags & 255;
    let where = "{o.name}: section {s.seg},{s.name}";
    if (s.flags & S_ATTR_DEBUG) != 0 || s.seg == "__DWARF" || s.seg == "__LLVM" { return NO_PLACE; }
    // unwind tables: the executable has none (see the top of this file)
    if s.seg == "__LD" || s.name == "__compact_unwind" || s.name == "__eh_frame" { return NO_PLACE; }
    if t == S_MOD_INIT_FUNC_POINTERS || t == S_MOD_TERM_FUNC_POINTERS || t == S_INIT_FUNC_OFFSETS {
        if s.size > 0 { err = "{where}: static constructors and destructors are not supported"; }
        return NO_PLACE;
    }
    if t >= S_THREAD_LOCAL_REGULAR && t <= S_THREAD_LOCAL_INIT_FUNCTION_POINTERS {
        if s.size > 0 { err = "{where}: thread-local variables are not supported"; }
        return NO_PLACE;
    }
    if t == S_NON_LAZY_SYMBOL_POINTERS || t == S_LAZY_SYMBOL_POINTERS || t == S_SYMBOL_STUBS || t == S_LAZY_DYLIB_SYMBOL_POINTERS ||
        t == S_INTERPOSING || t == S_DTRACE_DOF {
        if s.size > 0 { err = "{where}: section type {t} is not supported"; }
        return NO_PLACE;
    }
    if t == S_ZEROFILL || t == S_GB_ZEROFILL { return elf.BSS; }
    if (s.flags & (S_ATTR_PURE_INSTRUCTIONS | S_ATTR_SOME_INSTRUCTIONS)) != 0 { return elf.TEXT; }
    if s.seg == "__TEXT" {
        if hasAbs { return elf.RELRO; }
        return elf.RODATA;
    }
    if s.seg == "__DATA_CONST" || (s.seg == "__DATA" && s.name == "__const") { return elf.RELRO; }
    elf.DATA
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

fn addSym(ref Linker l, ref elf.Program p, str name, int sec, int off, int size, bool func) {
    ref l.progIdx.put(name, p.symName.len());
    ref p.addSymbol(name, sec, off, size, func, false);
}

fn copyInto(ref List<u8> to, view List<u8> d, int o, int n, bool zero) {
    var k = 0;
    while k < n {
        if zero { ref to.push(u8(0)); } else { ref to.push(d[o + k]); }
        k += 1;
    }
}

// place appends a linked section's contents to its Program section and
// names its start.
fn place(ref Linker l, ref elf.Program p, int oi, int i, int kind, view List<u8> d) {
    let s = l.objs[oi].secs[i];
    let align = maxi(s.align, 1);
    let src = l.objs[oi].base + s.off;
    let zf = kind == elf.BSS;
    var off = 0;
    if kind == elf.TEXT {
        pad(ref p.text, align);
        if align > 16 && align > p.textAlign { p.textAlign = align; }
        off = p.text.len();
        copyInto(ref p.text, d, src, s.size, false);
    } else if kind == elf.RODATA {
        pad(ref p.rodata, align);
        p.rodataAlign = maxi(p.rodataAlign, align);
        off = p.rodata.len();
        copyInto(ref p.rodata, d, src, s.size, zf);
    } else if kind == elf.RELRO {
        pad(ref p.relro, align);
        p.relroAlign = maxi(p.relroAlign, align);
        off = p.relro.len();
        copyInto(ref p.relro, d, src, s.size, zf);
    } else if kind == elf.DATA {
        pad(ref p.data, align);
        p.dataAlign = maxi(p.dataAlign, align);
        off = p.data.len();
        copyInto(ref p.data, d, src, s.size, zf);
    } else {
        p.bssSize = (p.bssSize + align - 1) / align * align;
        p.bssAlign = maxi(p.bssAlign, align);
        off = p.bssSize;
        p.bssSize += s.size;
    }
    l.objs[oi].place[i] = kind;
    l.objs[oi].placeOff[i] = off;
    let name = uniqueName(ref l, "{eobj.baseName(l.objs[oi].name)}({s.seg},{s.name})");
    l.objs[oi].secSym[i] = name;
    addSym(ref l, ref p, name, kind, off, s.size, kind == elf.TEXT);
}

// target resolves relocation symbol si of object oi (an extern
// relocation).
fn target(ref Linker l, ref elf.Program p, int oi, int si, int addend, bool got) : Target {
    if si >= l.objs[oi].syms.len() {
        l.err = "{l.objs[oi].name}: relocation against symbol {si}, which does not exist";
        return noTarget();
    }
    let s = l.objs[oi].syms[si];
    if isStab(s) {
        l.err = "{l.objs[oi].name}: relocation against debugging symbol {s.name}";
        return noTarget();
    }
    if !isGlobal(s) {
        if (s.typ & N_TYPE) != N_SECT {
            l.err = "{l.objs[oi].name}: relocation against local symbol {s.name} of type {s.typ & N_TYPE}";
            return noTarget();
        }
        let sec = s.sect - 1;
        let pl = l.objs[oi].place[sec];
        if pl < 0 {
            let x = l.objs[oi].secs[sec];
            l.err = "{l.objs[oi].name}: relocation against {s.name} in section {x.seg},{x.name}, which is not linked";
            return noTarget();
        }
        let off = s.value - l.objs[oi].secs[sec].addr;
        if !got || off == 0 {
            return Target { sym: l.objs[oi].secSym[sec], addend: off + addend, defined: true, weak: false };
        }
        // a GOT slot holds the symbol's own address: name it
        if l.objs[oi].localSym[si] == "" {
            let name = uniqueName(ref l, "{s.name}@{eobj.baseName(l.objs[oi].name)}");
            l.objs[oi].localSym[si] = name;
            addSym(ref l, ref p, name, pl, l.objs[oi].placeOff[sec] + off, 0, pl == elf.TEXT);
        }
        return Target { sym: l.objs[oi].localSym[si], addend: addend, defined: true, weak: false };
    }
    let n = progName(s.name);
    if l.defIdx.get(n) >= 0 { return Target { sym: n, addend: addend, defined: true, weak: false }; }
    if !s.name.startsWith("_") {
        l.err = "{l.objs[oi].name}: undefined symbol {s.name} has no leading underscore, so no C library defines it";
        return noTarget();
    }
    Target { sym: n, addend: addend, defined: false, weak: (s.desc & N_WEAK_REF) != 0 }
}

// sectTarget is the address objAddr (in the object's own address space)
// of section ordinal ord (a non-extern relocation's).
fn sectTarget(ref Linker l, int oi, int ord, int objAddr) : Target {
    if ord < 1 || ord > l.objs[oi].secs.len() {
        l.err = "{l.objs[oi].name}: relocation against section {ord}, which does not exist";
        return noTarget();
    }
    let x = l.objs[oi].secs[ord - 1];
    if l.objs[oi].place[ord - 1] < 0 {
        l.err = "{l.objs[oi].name}: relocation against section {x.seg},{x.name}, which is not linked";
        return noTarget();
    }
    Target { sym: l.objs[oi].secSym[ord - 1], addend: objAddr - x.addr, defined: true, weak: false }
}

// stub returns the stub for calls to an imported function, making it on
// first use: x86-64 jmp *GOT(sym)(%rip); arm64 adrp x16, GOT(sym)@PAGE;
// ldr x17, [x16, GOT(sym)@PAGEOFF]; br x17.
fn stub(ref Linker l, ref elf.Program p, view str sym) : str {
    let name = "{sym}@stub";
    if l.stubIdx.get(sym) >= 0 { return name; }
    ref l.stubIdx.put(sym, 1);
    pad(ref p.text, 16);
    let off = p.text.len();
    if l.a64 {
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
    addSym(ref l, ref p, name, elf.TEXT, off, p.text.len() - off, true);
    name
}

// slot returns a pointer in relro that holds the target's address, for
// data that refers to a symbol's GOT entry (POINTER_TO_GOT, x86-64 GOT in
// data): rebased for a symbol defined here, bound for an import.
fn slot(ref Linker l, ref elf.Program p, view Target tg) : str {
    let key = "{tg.sym}+{tg.addend}";
    let have = l.slotIdx.get(key);
    if have >= 0 { return p.symName[have]; }
    pad(ref p.relro, 8);
    p.relroAlign = maxi(p.relroAlign, 8);
    let off = p.relro.len();
    for z in 0..8 { ref p.relro.push(u8(0)); }
    let name = uniqueName(ref l, "{tg.sym}@got");
    ref l.slotIdx.put(key, p.symName.len());
    addSym(ref l, ref p, name, elf.RELRO, off, 8, false);
    ref p.addDataReloc(elf.RELRO, off, tg.sym, tg.addend);
    name
}

// isRuntimeHelper reports whether a symbol is one of the helpers clang
// calls in its static runtime library (libclang_rt.osx.a), which
// libSystem does not export: dyld would fail to bind it when the program
// starts. (The arithmetic helpers, ___udivti3 and such, are in libSystem.)
fn isRuntimeHelper(view str s) : bool {
    if s.startsWith("__aarch64_") { return true; }
    s == "__isOSVersionAtLeast" || s == "__isPlatformVersionAtLeast" || s == "__cpu_model" || s == "__cpu_indicator_init" || s == "__cpu_features2"
}

// contentAt reads the n bytes (sign-extended) a relocation patches.
fn contentAt(view List<u8> d, int at, int n) : int {
    if n == 8 { return rd64(d, at); }
    if n == 4 { return sext(rd32(d, at), 32); }
    if n == 2 { return sext(int(d[at]) | (int(d[at + 1]) << 8), 16); }
    sext(int(d[at]), 8)
}

// poke writes the n low bytes of v into a Program section at off.
fn poke(ref elf.Program p, int sec, int off, int v, int n) {
    var i = 0;
    while i < n {
        let b = u8((v >> (8 * i)) & 255);
        if sec == elf.TEXT { p.text[off + i] = b; }
        else if sec == elf.RODATA { p.rodata[off + i] = b; }
        else if sec == elf.RELRO { p.relro[off + i] = b; }
        else { p.data[off + i] = b; }
        i += 1;
    }
}

// locSec and locOff say where a Program symbol is: its section (-1 for
// none) and offset.
fn locSec(view Linker l, view elf.Program p, view str sym) : int {
    let i = l.progIdx.get(sym);
    if i < 0 { return -1; }
    p.symSection[i]
}

fn locOff(view Linker l, view elf.Program p, view str sym) : int { p.symOff[l.progIdx.get(sym)] }

// Reloc is one relocation entry.
struct Reloc {
    int addr;
    int symnum;
    bool pcrel;
    int len;
    bool ext;
    int typ;
}

fn readReloc(view List<u8> d, int e) : Reloc {
    let info = rd32(d, e + 4);
    Reloc {
        addr: rd32(d, e), symnum: info & 16777215, pcrel: ((info >> 24) & 1) != 0, len: (info >> 25) & 3, ext: ((info >> 27) & 1) != 0,
        typ: (info >> 28) & 15,
    }
}

// term is the address a relocation's symbol (extern) stands for, or, for
// a section (non-extern), how far the section moved: its new address less
// its address in the object.
fn term(ref Linker l, ref elf.Program p, int oi, view Reloc r) : Target {
    if r.ext { return target(ref l, ref p, oi, r.symnum, 0, false); }
    sectTarget(ref l, oi, r.symnum, 0)
}

fn relocName(bool a64, int t) : str {
    if a64 {
        let names = ["ARM64_RELOC_UNSIGNED", "ARM64_RELOC_SUBTRACTOR", "ARM64_RELOC_BRANCH26", "ARM64_RELOC_PAGE21", "ARM64_RELOC_PAGEOFF12",
            "ARM64_RELOC_GOT_LOAD_PAGE21", "ARM64_RELOC_GOT_LOAD_PAGEOFF12", "ARM64_RELOC_POINTER_TO_GOT", "ARM64_RELOC_TLVP_LOAD_PAGE21",
            "ARM64_RELOC_TLVP_LOAD_PAGEOFF12", "ARM64_RELOC_ADDEND", "ARM64_RELOC_AUTHENTICATED_POINTER"];
        if t < names.len { return names[t]; }
        return "arm64 relocation type {t}";
    }
    let names = ["X86_64_RELOC_UNSIGNED", "X86_64_RELOC_SIGNED", "X86_64_RELOC_BRANCH", "X86_64_RELOC_GOT_LOAD", "X86_64_RELOC_GOT",
        "X86_64_RELOC_SUBTRACTOR", "X86_64_RELOC_SIGNED_1", "X86_64_RELOC_SIGNED_2", "X86_64_RELOC_SIGNED_4", "X86_64_RELOC_TLV"];
    if t < names.len { return names[t]; }
    "x86-64 relocation type {t}"
}

// relocate turns the relocations of linked section si of object oi into
// the Program's.
fn relocate(ref Linker l, ref elf.Program p, int oi, int si, view List<u8> d) {
    let s = l.objs[oi].secs[si];
    let kind = l.objs[oi].place[si];
    let base = l.objs[oi].placeOff[si];
    let ob = l.objs[oi].base;
    let a64 = l.a64;
    var pending = 0;
    var hasPending = false;
    var k = 0;
    while k < s.nreloc {
        let e = ob + s.reloff + k * 8;
        k += 1;
        if (rd32(d, e) & 2147483648) != 0 {
            l.err = "{l.objs[oi].name}: scattered relocation in {s.seg},{s.name}, which x86-64 and arm64 objects do not have";
            return;
        }
        let r = readReloc(d, e);
        if a64 && r.typ == ARM64_RELOC_ADDEND {
            pending = sext(r.symnum, 24);
            hasPending = true;
            continue;
        }
        let pa = pending;
        let hadAddend = hasPending;
        pending = 0;
        hasPending = false;
        let n = 1 << r.len;
        let where = "{l.objs[oi].name}({s.seg},{s.name}+{r.addr})";
        if r.addr < 0 || r.addr + n > s.size {
            l.err = "{where}: relocation outside the section";
            return;
        }
        if kind == elf.BSS {
            l.err = "{where}: relocation in zero-filled section";
            return;
        }
        let at = base + r.addr;
        let content = contentAt(d, ob + s.off + r.addr, n);
        let rn = relocName(a64, r.typ);

        // SUBTRACTOR and the UNSIGNED after it: A - B + content
        if (a64 && r.typ == ARM64_RELOC_SUBTRACTOR) || (!a64 && r.typ == X86_64_RELOC_SUBTRACTOR) {
            if k >= s.nreloc {
                l.err = "{where}: {rn} without the UNSIGNED after it";
                return;
            }
            let r2 = readReloc(d, ob + s.reloff + k * 8);
            k += 1;
            if r2.typ != 0 || r2.addr != r.addr || r2.len != r.len || (r.len != 2 && r.len != 3) {
                l.err = "{where}: {rn} not followed by a matching UNSIGNED relocation";
                return;
            }
            let tb = term(ref l, ref p, oi, r);
            if l.err != "" { return; }
            let ta = term(ref l, ref p, oi, r2);
            if l.err != "" { return; }
            if !ta.defined || !tb.defined {
                l.err = "{where}: difference of addresses involving {if ta.defined { tb.sym } else { ta.sym }}, which a shared library defines";
                return;
            }
            let sa = locSec(l, p, ta.sym);
            let sb = locSec(l, p, tb.sym);
            if sa < 0 || sb < 0 {
                l.err = "{where}: difference of addresses of {ta.sym} and {tb.sym}, one of which is not placed";
                return;
            }
            if sa == sb {
                // both in one Program section, which moves as a whole: a
                // constant
                let v = content + locOff(l, p, ta.sym) + ta.addend - locOff(l, p, tb.sym) - tb.addend;
                poke(ref p, kind, at, v, n);
            } else if sb == kind {
                // B is in this section: the value is A's address less this
                // place's, plus a constant
                let a = content + ta.addend - tb.addend + at - locOff(l, p, tb.sym);
                if kind == elf.TEXT {
                    if a64 || n != 4 {
                        l.err = "{where}: {rn} in code to {ta.sym} is not supported";
                        return;
                    }
                    ref p.textRelocs.push(x86.Reloc { off: at, kind: x86.REL_PC32, sym: ta.sym, addend: a });
                } else {
                    ref p.addXReloc(kind, at, if n == 8 { elf.XR_PC64 } else { elf.XR_PC32 }, ta.sym, a);
                }
            } else {
                l.err = "{where}: difference of addresses of {ta.sym} and {tb.sym} in different sections, which is not supported";
                return;
            }
            continue;
        }

        // UNSIGNED: an absolute address
        if r.typ == 0 {
            if r.pcrel || r.len != 3 {
                l.err = "{where}: {n}-byte absolute address; the executable is position independent: build it with -fPIC";
                return;
            }
            if kind != elf.RELRO && kind != elf.DATA {
                let what = if kind == elf.TEXT { "code" } else { "read-only data" };
                l.err = "{where}: absolute address in {what}, which cannot be relocated; build it with -fPIC";
                return;
            }
            let tg = if r.ext { target(ref l, ref p, oi, r.symnum, content, false) } else { sectTarget(ref l, oi, r.symnum, content) };
            if l.err != "" { return; }
            if !tg.defined && tg.weak { ref p.weakImports.put(tg.sym, 1); }
            if !tg.defined && isRuntimeHelper(tg.sym) {
                l.err = "{where}: _{tg.sym} is a helper in clang's static runtime library (libclang_rt), which bic does not link";
                return;
            }
            ref p.addDataReloc(kind, at, tg.sym, tg.addend);
            continue;
        }

        if a64 {
            relocA64(ref l, ref p, oi, si, r, at, content, pa, hadAddend, where, d);
        } else {
            relocX64(ref l, ref p, oi, si, r, at, content, where, d);
        }
        if l.err != "" { return; }
    }
}

// checkImport reports whether a relocation may refer to its target: one
// defined here always, an import only from a call (through a stub) or
// through the GOT; else it sets the error.
fn checkImport(ref Linker l, view Target tg, view str where, bool call) : bool {
    if tg.defined { return true; }
    if isRuntimeHelper(tg.sym) {
        l.err = "{where}: _{tg.sym} is a helper in clang's static runtime library (libclang_rt), which bic does not link";
        return false;
    }
    if !call {
        l.err = "{where}: PC-relative reference to _{tg.sym}, which a shared library defines; build it with -fPIC";
        return false;
    }
    true
}

fn relocX64(ref Linker l, ref elf.Program p, int oi, int si, view Reloc r, int at, int content, view str where, view List<u8> d) {
    let s = l.objs[oi].secs[si];
    let kind = l.objs[oi].place[si];
    let rn = relocName(false, r.typ);
    let t = r.typ;
    if t == X86_64_RELOC_TLV {
        l.err = "{where}: thread-local variables are not supported";
        return;
    }
    if t == X86_64_RELOC_SIGNED || t == X86_64_RELOC_BRANCH || t == X86_64_RELOC_SIGNED_1 || t == X86_64_RELOC_SIGNED_2 || t == X86_64_RELOC_SIGNED_4 {
        if !r.pcrel || r.len != 2 {
            l.err = "{where}: {rn} that is not a 32-bit PC-relative field";
            return;
        }
        // the bytes of the instruction after the field
        let after = if t == X86_64_RELOC_SIGNED_1 { 1 } else if t == X86_64_RELOC_SIGNED_2 { 2 } else if t == X86_64_RELOC_SIGNED_4 { 4 } else { 0 };
        var tg = noTarget();
        if r.ext {
            // the field is S + content - (P + 4), whatever follows it
            tg = target(ref l, ref p, oi, r.symnum, content - 4, false);
        } else {
            // the field holds the target's address in the object less the
            // end of the instruction
            let objAddr = s.addr + r.addr + 4 + after + content;
            tg = sectTarget(ref l, oi, r.symnum, objAddr);
            tg.addend -= 4 + after;
        }
        if l.err != "" { return; }
        if !checkImport(ref l, tg, where, t == X86_64_RELOC_BRANCH && kind == elf.TEXT) { return; }
        var sym = tg.sym;
        if !tg.defined { sym = stub(ref l, ref p, tg.sym); }
        if kind == elf.TEXT {
            ref p.textRelocs.push(x86.Reloc { off: at, kind: x86.REL_PC32, sym: sym, addend: tg.addend });
        } else {
            ref p.addXReloc(kind, at, elf.XR_PC32, sym, tg.addend);
        }
        return;
    }
    if t == X86_64_RELOC_GOT_LOAD || t == X86_64_RELOC_GOT {
        if !r.ext {
            l.err = "{where}: {rn} against a section";
            return;
        }
        if r.pcrel && r.len == 2 {
            let tg = target(ref l, ref p, oi, r.symnum, content - 4, t == X86_64_RELOC_GOT_LOAD);
            if l.err != "" { return; }
            if !tg.defined && tg.weak { ref p.weakImports.put(tg.sym, 1); }
            if !checkImport(ref l, tg, where, true) { return; }
            if kind == elf.TEXT {
                let ob = l.objs[oi].base + s.off;
                if t == X86_64_RELOC_GOT_LOAD && tg.defined && r.addr >= 2 && d[ob + r.addr - 2] == u8(139) {
                    // movq sym@GOTPCREL(%rip), %r -> leaq sym(%rip), %r
                    poke(ref p, elf.TEXT, at - 2, 141, 1);
                    ref p.textRelocs.push(x86.Reloc { off: at, kind: x86.REL_PC32, sym: tg.sym, addend: tg.addend });
                } else {
                    ref p.textRelocs.push(x86.Reloc { off: at, kind: x86.REL_GOTPC32, sym: tg.sym, addend: tg.addend });
                }
                return;
            }
            // in data: the PC-relative address of a pointer to the symbol
            let tg0 = Target { sym: tg.sym, addend: 0, defined: tg.defined, weak: tg.weak };
            let sl = slot(ref l, ref p, tg0);
            ref p.addXReloc(kind, at, elf.XR_PC32, sl, tg.addend);
            return;
        }
        if !r.pcrel && r.len == 3 && kind != elf.TEXT && t == X86_64_RELOC_GOT {
            let tg = target(ref l, ref p, oi, r.symnum, 0, false);
            if l.err != "" { return; }
            if !tg.defined && tg.weak { ref p.weakImports.put(tg.sym, 1); }
            let sl = slot(ref l, ref p, tg);
            ref p.addDataReloc(kind, at, sl, content);
            return;
        }
        l.err = "{where}: {rn} of {1 << r.len} bytes is not supported";
        return;
    }
    l.err = "{where}: {rn} is not supported";
}

// pageoffKind is the arm64 relocation kind of the instruction a PAGEOFF12
// relocation patches: an ADD (immediate) or a load or store (unsigned
// offset, scaled by its size).
fn pageoffKind(int w) : int {
    if (w & 528482304) == 285212672 { return arm64.REL_ADD_LO12; }
    if (w & 989855744) == 956301312 { return arm64.REL_LDST_LO12; }
    -1
}

fn relocA64(ref Linker l, ref elf.Program p, int oi, int si, view Reloc r, int at, int content, int pa, bool hadAddend, view str where, view List<u8> d) {
    let s = l.objs[oi].secs[si];
    let kind = l.objs[oi].place[si];
    let rn = relocName(true, r.typ);
    let t = r.typ;
    if t == ARM64_RELOC_TLVP_LOAD_PAGE21 || t == ARM64_RELOC_TLVP_LOAD_PAGEOFF12 {
        l.err = "{where}: thread-local variables are not supported";
        return;
    }
    if t == ARM64_RELOC_AUTHENTICATED_POINTER {
        l.err = "{where}: {rn} is arm64e's; build it for arm64";
        return;
    }
    if t == ARM64_RELOC_POINTER_TO_GOT {
        if !r.ext {
            l.err = "{where}: {rn} against a section";
            return;
        }
        let tg = target(ref l, ref p, oi, r.symnum, 0, false);
        if l.err != "" { return; }
        if !tg.defined && tg.weak { ref p.weakImports.put(tg.sym, 1); }
        if !checkImport(ref l, tg, where, true) { return; }
        if kind == elf.TEXT {
            l.err = "{where}: {rn} in code is not supported";
            return;
        }
        let sl = slot(ref l, ref p, tg);
        if r.pcrel && r.len == 2 {
            ref p.addXReloc(kind, at, elf.XR_PC32, sl, content);
        } else if !r.pcrel && r.len == 3 {
            if kind != elf.RELRO && kind != elf.DATA {
                l.err = "{where}: absolute address in read-only data, which cannot be relocated";
                return;
            }
            ref p.addDataReloc(kind, at, sl, content);
        } else {
            l.err = "{where}: {rn} of {1 << r.len} bytes is not supported";
        }
        return;
    }
    if kind != elf.TEXT {
        l.err = "{where}: {rn} outside code is not supported";
        return;
    }
    if r.len != 2 {
        l.err = "{where}: {rn} of {1 << r.len} bytes";
        return;
    }
    let ob = l.objs[oi].base + s.off;
    let w = rd32(d, ob + r.addr);
    if t == ARM64_RELOC_BRANCH26 {
        var tg = noTarget();
        if r.ext {
            tg = target(ref l, ref p, oi, r.symnum, pa, false);
        } else {
            tg = sectTarget(ref l, oi, r.symnum, s.addr + r.addr + sext(w & 67108863, 26) * 4 + pa);
        }
        if l.err != "" { return; }
        if !checkImport(ref l, tg, where, true) { return; }
        var sym = tg.sym;
        if !tg.defined {
            if tg.addend != 0 {
                l.err = "{where}: call to _{tg.sym}+{tg.addend}, an offset into an imported function";
                return;
            }
            sym = stub(ref l, ref p, tg.sym);
        }
        ref p.textRelocs.push(x86.Reloc { off: at, kind: arm64.REL_CALL26, sym: sym, addend: tg.addend });
        return;
    }
    if t == ARM64_RELOC_PAGE21 || t == ARM64_RELOC_PAGEOFF12 {
        if !r.ext {
            // the instruction cannot hold the target's address
            l.err = "{where}: {rn} against a section, which is not supported";
            return;
        }
        let tg = target(ref l, ref p, oi, r.symnum, pa, false);
        if l.err != "" { return; }
        if !checkImport(ref l, tg, where, false) { return; }
        var ak = arm64.REL_ADR_PAGE;
        if t == ARM64_RELOC_PAGEOFF12 {
            ak = pageoffKind(w);
            if ak < 0 {
                l.err = "{where}: {rn} on an instruction ({w:08x}) that is neither an ADD nor a load or store";
                return;
            }
        }
        ref p.textRelocs.push(x86.Reloc { off: at, kind: ak, sym: tg.sym, addend: tg.addend });
        return;
    }
    if t == ARM64_RELOC_GOT_LOAD_PAGE21 || t == ARM64_RELOC_GOT_LOAD_PAGEOFF12 {
        if !r.ext || (hadAddend && pa != 0) {
            l.err = "{where}: {rn} against a section or with an addend";
            return;
        }
        let tg = target(ref l, ref p, oi, r.symnum, 0, true);
        if l.err != "" { return; }
        if !tg.defined && tg.weak { ref p.weakImports.put(tg.sym, 1); }
        if !checkImport(ref l, tg, where, true) { return; }
        if t == ARM64_RELOC_GOT_LOAD_PAGEOFF12 && (w & 4290772992) != 4181721088 {
            l.err = "{where}: {rn} on an instruction ({w:08x}) that is not a 64-bit LDR";
            return;
        }
        let ak = if t == ARM64_RELOC_GOT_LOAD_PAGE21 { arm64.REL_GOT_PAGE } else { arm64.REL_GOT_LO12 };
        ref p.textRelocs.push(x86.Reloc { off: at, kind: ak, sym: tg.sym, addend: 0 });
        return;
    }
    l.err = "{where}: {rn} is not supported";
}

// link merges the objects and archives into p (whose arch says which CPU
// they must be for); it returns "" or the error.
fn link(ref elf.Program p, view List<eobj.Input> ins) : str {
    var l = Linker {
        a64: p.arch == elf.ARM64, objs: List<Obj>(), defIdx: util.StrMap.new(), defs: List<Def>(), wanted: util.StrMap.new(),
        used: util.StrMap.new(), progIdx: util.StrMap.new(), stubIdx: util.StrMap.new(), slotIdx: util.StrMap.new(), err: "",
    };
    // Bismuth's definitions, and the names its code imports
    var i = 0;
    while i < p.symName.len() {
        let n = p.symName[i];
        ref l.used.put(n, 1);
        ref l.progIdx.put(n, i);
        if l.defIdx.get(n) < 0 {
            ref l.defIdx.put(n, l.defs.len());
            ref l.defs.push(Def { obj: -1, sym: -1, weak: false, common: false });
        }
        i += 1;
    }
    for r in p.textRelocs { want(ref l, r.sym); }
    for s in p.drSym { want(ref l, s); }

    // the objects, and the archives' members
    i = 0;
    while i < ins.len() {
        let d = ins[i].data;
        if eobj.isArchive(d) {
            members(ref l, d, i, ins[i].name);
        } else if eobj.isThinArchive(d) {
            return "{ins[i].name}: thin archives are not supported; make a regular one (ar rcs)";
        } else if isMachO(d, 0) {
            ref l.objs.push(newObj(ins[i].name, i, 0, d.len(), -1, ins[i].lazy));
        } else if isFat(d) {
            return "{ins[i].name}: a universal (fat) file; take the slice for the target out with lipo -thin";
        } else if eobj.isElf(d, 0) {
            return "{ins[i].name}: an ELF object, which links into Linux executables; build it for macOS";
        } else if isBitcode(d, 0) {
            return "{ins[i].name}: LLVM bitcode, not a Mach-O object (built with -flto? build without link-time optimization)";
        } else {
            return "{ins[i].name}: not a Mach-O object or archive";
        }
        if l.err != "" { return l.err; }
        i += 1;
    }
    i = 0;
    while i < l.objs.len() {
        let e = parseObj(ref l.objs[i], ins[l.objs[i].input].data, l.a64);
        if e != "" { return e; }
        i += 1;
    }
    i = 0;
    while i < l.objs.len() {
        if !l.objs[i].lazy {
            load(ref l, i);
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
                load(ref l, i);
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
        let ob = l.objs[i].base;
        // which sections hold absolute pointers (an UNSIGNED not after a
        // SUBTRACTOR)
        var hasAbs = util.bools(l.objs[i].secs.len(), false);
        var k = 0;
        while k < l.objs[i].secs.len() {
            let x = l.objs[i].secs[k];
            var j = 0;
            var afterSub = false;
            while j < x.nreloc {
                let r = readReloc(d, ob + x.reloff + j * 8);
                let sub = (l.a64 && r.typ == ARM64_RELOC_SUBTRACTOR) || (!l.a64 && r.typ == X86_64_RELOC_SUBTRACTOR);
                if r.typ == 0 && !afterSub && !r.pcrel { hasAbs[k] = true; }
                if l.a64 && r.typ == ARM64_RELOC_POINTER_TO_GOT && !r.pcrel { hasAbs[k] = true; }
                afterSub = sub;
                j += 1;
            }
            k += 1;
        }
        k = 0;
        while k < l.objs[i].secs.len() {
            var err = "";
            let kind = sectionKind(l.objs[i], k, hasAbs[k], ref err);
            if err != "" { return err; }
            if kind != NO_PLACE { place(ref l, ref p, i, k, kind, d); }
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
        let n = progName(s.name);
        if df.common {
            let align = 1 << ((s.desc >> 8) & 15);
            p.bssSize = (p.bssSize + align - 1) / align * align;
            p.bssAlign = maxi(p.bssAlign, align);
            addSym(ref l, ref p, n, elf.BSS, p.bssSize, s.value, false);
            p.bssSize += s.value;
        } else {
            let sec = s.sect - 1;
            let pl = if (s.typ & N_TYPE) == N_SECT { l.objs[df.obj].place[sec] } else { NO_PLACE };
            if pl < 0 {
                // an absolute symbol, or one in a section left out: not
                // linked; a reference to it is an import
                ref l.defIdx.put(n, -1);
                i += 1;
                continue;
            }
            let off = l.objs[df.obj].placeOff[sec] + s.value - l.objs[df.obj].secs[sec].addr;
            addSym(ref l, ref p, n, pl, off, 0, pl == elf.TEXT);
        }
        ref l.used.put(n, 1);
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
            if l.objs[i].place[k] >= 0 && l.objs[i].secs[k].nreloc > 0 {
                relocate(ref l, ref p, i, k, d);
                if l.err != "" { return l.err; }
            }
            k += 1;
        }
        i += 1;
    }
    ""
}
