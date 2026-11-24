// coff: links static C code into a Windows executable, the twin of
// melf/objlink.bi for PE. It reads COFF objects (.obj, .o) for x86-64,
// /bigobj ones included, and archives of them (.lib, .a: "!<arch>" with
// the linker members and MSVC's or GNU's long names), and merges them into
// the elf.Program bic made of the Bismuth code before pe.linkDebug lays out
// the image; what the Program has no form for goes to a pe.Extra:
//
//   - sections: code goes to text, read-only data to rodata (or relro when
//     it holds absolute pointers), writable data to data, uninitialized
//     data to bss and .tls$ to the thread-local template, each at its
//     alignment. .pdata is gathered into the image's .pdata, the exception
//     directory (.xdata, the unwind information it points at, stays
//     read-only data). A COMDAT
//     section (C++ inline functions and vtables, mingw's .refptr) is taken
//     from the first object that has its symbol, and its associative
//     sections (.pdata$, .xdata$) go with it. .drectve, debug sections and
//     other LNK_REMOVE or discardable sections are left out.
//   - symbols: Bismuth's, the objects' and archive members' (taken while
//     they define a symbol still needed, as link.exe does) resolve against
//     each other, strong over weak and common; a weak external takes its
//     default when nothing else defines it. A few helpers that live in the
//     C compilers' static runtimes are made here when needed (synth):
//     ___chkstk_ms and __chkstk (stack probes), the printf family over
//     the UCRT's __stdio_common_ functions, _fltused, the /GS cookie and
//     _tls_index. Anything else nothing defines is imported from a DLL
//     (dllFor): the one the Bismuth program imports it from, else the one
//     an import library among the inputs names (short import members, and
//     dlltool's long ones), else the C runtime (ucrtbase.dll, which the
//     Bismuth runtime uses too) for a lower-case or underscore name and
//     kernel32.dll for a Win32 one, with the exceptions in guessDll. A C++
//     name (the GNU ABI's _Z...) that nothing defines or imports is an
//     error, listing every such name and what needs it: no system DLL
//     exports one, so the program would not start.
//   - relocations (AMD64): REL32 and REL32_1 to _5 in code and data (to an
//     import: through its IAT slot for __imp_X, or a stub, jmp
//     *IAT(X)(%rip), for a direct call or a function's address), ADDR64
//     (base relocations, in code too), ADDR32NB (RVAs: .pdata, .xdata and
//     __ImageBase-relative tables), SECREL (thread-local variables) and
//     SECTION.
//   - static constructors (.ctors, .CRT$XI* and .CRT$XC*) run from the
//     entry stub before main; TLS callbacks (.CRT$XL*) go in the TLS
//     directory.
//
// Not supported, with errors that say so: ADDR32 (a 32-bit absolute
// address), destructors in .dtors and terminators (.CRT$XP*, .CRT$XT*),
// imports by ordinal, and LTO (bitcode) members. A variable a DLL exports
// must be declared __declspec(dllimport): mingw's auto-import is not done.

import util;
import mx86.x86;
import melf.elf;
import melf.objlink;
import mpe.pe;

const MACHINE_AMD64 = 34404;

// section characteristics
const SCN_CNT_CODE = 32;
const SCN_CNT_UNINIT = 128;
const SCN_LNK_INFO = 512;
const SCN_LNK_REMOVE = 2048;
const SCN_LNK_COMDAT = 4096;
const SCN_NRELOC_OVFL = 16777216;
const SCN_DISCARDABLE = 33554432;
const SCN_EXECUTE = 536870912;
const SCN_WRITE = 2147483648;

const SYM_UNDEFINED = 0;
const SYM_ABSOLUTE = -1;

// storage classes; CLASS_AUX marks an auxiliary record's slot
const CLASS_EXTERNAL = 2;
const CLASS_STATIC = 3;
const CLASS_WEAK_EXTERNAL = 105;
const CLASS_AUX = -1;

// COMDAT selections
const SEL_NODUPLICATES = 1;
const SEL_ASSOCIATIVE = 5;

// IMAGE_REL_AMD64_*
const R_ABSOLUTE = 0;
const R_ADDR64 = 1;
const R_ADDR32 = 2;
const R_ADDR32NB = 3;
const R_REL32 = 4;
const R_REL32_5 = 9;
const R_SECTION = 10;
const R_SECREL = 11;

// places of a section beyond the Program's sections (elf.TEXT to
// elf.BSS, and pe.TLS)
const NO_PLACE = -1;
const DISCARDED = -2;
const PENDING = -3;   // .pdata, placed after every other section (pe.PDATA)

// target kinds
const T_DEF = 0;      // a Program symbol (or __ImageBase)
const T_IMPORT = 1;   // a function (or variable) a DLL exports: sym
const T_IMPGOT = 2;   // __imp_X: the IAT slot (or local GOT slot) of sym X
const T_NULL = 3;     // an undefined weak external: address 0

struct Sec {
    str name;
    int chars;
    int off;       // the raw data, relative to the object
    int size;
    int relOff;
    int nrel;
    int align;
    int sel;       // COMDAT selection, 0 if not COMDAT
    int assoc;     // an associative COMDAT's section (1-based)
}

struct Sym {
    str name;
    int value;
    int sec;       // 1-based section; 0 undefined, -1 absolute, -2 debug
    int cls;
    int tag;       // a weak external's default symbol
    bool secDef;   // a section's own symbol (with the section definition)
}

// Obj is an object: a file, or a member of an archive.
struct Obj {
    str name;
    int input;        // its bytes are inputs[input].data[base:base+size]
    int base;
    int size;
    bool lazy;
    bool loaded;
    List<Sec> secs;   // section number i + 1 at i
    List<Sym> syms;   // by symbol table index, auxiliary records included
    // per section: where it went (a Program section, NO_PLACE, DISCARDED or
    // PENDING), its offset there and the Program symbol naming its start
    List<int> place;
    List<int> placeOff;
    List<str> secSym;
}

// Def is where a global symbol is defined: an object's symbol, Bismuth's
// (obj -1) or one made here (obj -2).
struct Def {
    int obj;
    int sym;
    bool weak;
    bool common;
}

// Target is what a relocation refers to.
struct Target {
    int kind;
    str sym;
    int addend;
}

// Ctor is a static constructor or TLS callback found in a section: name
// orders them (the section's), seq keeps the objects' order within one.
struct Ctor {
    str sec;
    int seq;
    str sym;
}

// Linker is the state of one link.
struct Linker {
    List<Obj> objs;
    util.StrMap defIdx;      // name -> defs index (-1: known not to be defined)
    List<Def> defs;
    util.StrMap wanted;      // names referenced and not yet defined
    List<str> wantedNames;
    util.StrMap comdats;     // COMDAT symbols taken
    util.StrMap used;        // Program symbol names
    util.StrMap pIdx;        // Program symbol name -> its index
    util.StrMap stubIdx;     // imported function -> its stub
    util.StrMap nulls;       // weak externals left undefined
    util.StrMap aliasIdx;    // weak external -> aliasTo index
    List<str> aliasTo;
    util.StrMap libDll;      // import libraries' symbols -> libDlls index
    List<str> libDlls;
    List<Ctor> ctors;
    List<Ctor> tlsCbs;
    util.StrMap undefIdx;    // C++ names nothing defines -> 1
    List<str> undef;         // those names, each with what needs it first
    str err;
}

fn rd16(view List<u8> d, int o) : int { objlink.rd16(d, o) }
fn rd32(view List<u8> d, int o) : int { objlink.rd32(d, o) }
fn rd64(view List<u8> d, int o) : int { objlink.rd64(d, o) }

fn sx16(int v) : int { if v >= 32768 { v - 65536 } else { v } }
fn sx32(int v) : int { if v >= 2147483648 { v - 4294967296 } else { v } }

fn maxi(int a, int b) : int { if a > b { a } else { b } }

// isBigObj reports whether d[b:] is an ANON_OBJECT_HEADER_BIGOBJ (cl
// /bigobj, gas -mbig-obj): version 2 and its class GUID.
fn isBigObj(view List<u8> d, int b) : bool {
    d.len() >= b + 56 && rd16(d, b) == 0 && rd16(d, b + 2) == 65535 && rd16(d, b + 4) >= 2 && rd32(d, b + 12) == 3518669255
}

// isShortImport reports whether d[b:] is a short import member (an import
// library's: IMPORT_OBJECT_HEADER, version 0).
fn isShortImport(view List<u8> d, int b, int n) : bool {
    n >= 20 && rd16(d, b) == 0 && rd16(d, b + 2) == 65535 && rd16(d, b + 4) == 0
}

fn isBitcode(view List<u8> d, int b, int n) : bool {
    n >= 4 && ((d[b] == u8(66) && d[b + 1] == u8(67) && d[b + 2] == u8(192) && d[b + 3] == u8(222)) ||
            (d[b] == u8(222) && d[b + 1] == u8(192) && d[b + 2] == u8(23) && d[b + 3] == u8(11)))
}

fn machineName(int m) : str {
    if m == 332 { return "x86 (i386)"; }
    if m == 43620 { return "arm64"; }
    if m == 452 { return "arm"; }
    if m == 42561 { return "arm64ec"; }
    "machine {m}"
}

// isCoff reports whether d[b:b+n] is an AMD64 COFF object; for one of
// another machine, err says so.
fn isCoff(view List<u8> d, int b, int n, view str name, ref str err) : bool {
    if isBigObj(d, b) {
        let m = rd16(d, b + 6);
        if m != MACHINE_AMD64 {
            err = "{name}: {machineName(m)} code, but the executable is x86-64";
            return false;
        }
        return true;
    }
    if n < 20 { return false; }
    let m = rd16(d, b);
    if m == MACHINE_AMD64 { return true; }
    if m == 332 || m == 43620 || m == 452 || m == 42561 {
        err = "{name}: {machineName(m)} code, but the executable is x86-64";
    }
    false
}

fn newObj(str name, int input, int base, int size, bool lazy) : Obj {
    Obj {
        name: name, input: input, base: base, size: size, lazy: lazy, loaded: false, secs: List<Sec>(), syms: List<Sym>(), place: List<int>(),
        placeOff: List<int>(), secSym: List<str>(),
    }
}

// base64Dec decodes a section name's "//" offset (link.exe's base 64).
fn base64Dec(view str s) : int {
    var v = 0;
    var i = 0;
    while i < s.len() {
        let c = int(s.byteAt(i));
        var x = 0;
        if c >= 65 && c <= 90 { x = c - 65; }
        else if c >= 97 && c <= 122 { x = c - 71; }
        else if c >= 48 && c <= 57 { x = c + 4; }
        else if c == 43 { x = 62; }
        else if c == 47 { x = 63; }
        else { return -1; }
        v = v * 64 + x;
        i += 1;
    }
    v
}

// parseObj reads an object's sections and symbols.
fn parseObj(ref Obj o, view List<u8> d) : str {
    let b = o.base;
    let big = isBigObj(d, b);
    var nsec = 0;
    var symoff = 0;
    var nsym = 0;
    var shoff = 0;
    if big {
        nsec = rd32(d, b + 44);
        symoff = rd32(d, b + 48);
        nsym = rd32(d, b + 52);
        shoff = 56;
    } else {
        if rd16(d, b) != MACHINE_AMD64 { return "{o.name}: not an x86-64 COFF object"; }
        nsec = rd16(d, b + 2);
        symoff = rd32(d, b + 8);
        nsym = rd32(d, b + 12);
        shoff = 20 + rd16(d, b + 16);
    }
    let ssize = if big { 20 } else { 18 };
    let strtab = symoff + nsym * ssize;
    if shoff + nsec * 40 > o.size { return "{o.name}: section headers out of bounds"; }
    if nsym > 0 && strtab + 4 > o.size { return "{o.name}: symbol table out of bounds"; }
    let strEnd = if nsym > 0 { strtab + rd32(d, b + strtab) } else { strtab };
    var i = 0;
    while i < nsec {
        let h = b + shoff + i * 40;
        var name = objlink.cstrAt(d, h, h + 8);
        if name.startsWith("//") {
            let k = base64Dec(name.sub(2, name.len()));
            name = objlink.cstrAt(d, b + strtab + k, b + strEnd);
        } else if name.startsWith("/") {
            let k = objlink.parseDec(name.sub(1, name.len()));
            if k < 0 { return "{o.name}: bad section name {name}"; }
            name = objlink.cstrAt(d, b + strtab + k, b + strEnd);
        }
        let chars = rd32(d, h + 36);
        var relOff = rd32(d, h + 24);
        var nrel = rd16(d, h + 32);
        if (chars & SCN_NRELOC_OVFL) != 0 && nrel == 65535 {
            // the count is in the first relocation's address
            nrel = rd32(d, b + relOff) - 1;
            relOff += 10;
        }
        let a = (chars >> 20) & 15;
        let s = Sec {
            name: name, chars: chars, off: rd32(d, h + 20), size: rd32(d, h + 16), relOff: relOff, nrel: nrel,
            align: if a == 0 { 16 } else { 1 << (a - 1) }, sel: 0, assoc: 0,
        };
        if (chars & SCN_CNT_UNINIT) == 0 && s.size > 0 && (s.off <= 0 || s.off + s.size > o.size) { return "{o.name}: section {name} out of bounds"; }
        if nrel > 0 && (relOff <= 0 || relOff + nrel * 10 > o.size) { return "{o.name}: relocations of {name} out of bounds"; }
        ref o.secs.push(s);
        ref o.place.push(NO_PLACE);
        ref o.placeOff.push(0);
        ref o.secSym.push("");
        i += 1;
    }
    var k = 0;
    while k < nsym {
        let e = b + symoff + k * ssize;
        var name = "";
        if rd32(d, e) == 0 {
            name = objlink.cstrAt(d, b + strtab + rd32(d, e + 4), b + strEnd);
        } else {
            name = objlink.cstrAt(d, e, e + 8);
        }
        let sec = if big { sx32(rd32(d, e + 12)) } else { sx16(rd16(d, e + 12)) };
        let cls = int(d[e + ssize - 2]);
        let naux = int(d[e + ssize - 1]);
        var sy = Sym { name: name, value: rd32(d, e + 8), sec: sec, cls: cls, tag: -1, secDef: false };
        if naux > 0 && k + naux < nsym {
            let a = e + ssize;
            if cls == CLASS_STATIC && sec > 0 && sec <= nsec && sy.value == 0 && name == o.secs[sec - 1].name {
                // the section definition: COMDAT selection and association
                sy.secDef = true;
                if (o.secs[sec - 1].chars & SCN_LNK_COMDAT) != 0 {
                    o.secs[sec - 1].sel = int(d[a + 14]);
                    o.secs[sec - 1].assoc = rd16(d, a + 12) | (if big { rd16(d, a + 16) << 16 } else { 0 });
                }
            } else if cls == CLASS_WEAK_EXTERNAL {
                sy.tag = rd32(d, a);
            }
        }
        ref o.syms.push(sy);
        var j = 0;
        while j < naux {
            ref o.syms.push(Sym { name: "", value: 0, sec: 0, cls: CLASS_AUX, tag: -1, secDef: false });
            j += 1;
        }
        k += 1 + naux;
    }
    ""
}

// shortImport records a short import member's symbol and DLL.
fn shortImport(ref Linker l, view List<u8> d, int b, int n) {
    let typ = rd16(d, b + 18);
    let nameType = (typ >> 2) & 7;
    let sym = objlink.cstrAt(d, b + 20, b + n);
    let dll = objlink.cstrAt(d, b + 21 + sym.len(), b + n);
    if sym == "" || dll == "" { return; }
    // by ordinal: no name to import by (pe imports by name)
    if nameType == 0 { return; }
    var imp = "{sym}";
    if nameType == 2 || nameType == 3 {
        while imp.len() > 0 && (imp.byteAt(0) == u8(63) || imp.byteAt(0) == u8(64) || imp.byteAt(0) == u8(95)) { imp = imp.sub(1, imp.len()); }
        if nameType == 3 {
            let at = imp.find("@") ?? -1;
            if at > 0 { imp = imp.sub(0, at); }
        }
    } else if nameType == 4 {
        imp = objlink.cstrAt(d, b + 22 + sym.len() + dll.len(), b + n);
    }
    // a name imported under another one is not supported: pe imports a
    // symbol by its own name
    if imp != sym { return; }
    addLibDll(ref l, sym, dll);
}

fn addLibDll(ref Linker l, view str sym, view str dll) {
    if l.libDll.get(sym) >= 0 { return; }
    var di = -1;
    var i = 0;
    while i < l.libDlls.len() {
        if l.libDlls[i] == dll { di = i; }
        i += 1;
    }
    if di < 0 {
        di = l.libDlls.len();
        ref l.libDlls.push("{dll}");
    }
    ref l.libDll.put(sym, di);
}

fn hasIdata(view Obj o) : bool {
    for s in o.secs {
        if s.name.startsWith(".idata$") { return true; }
    }
    false
}

// relocSymAt is the name of the symbol the relocation at offset at of
// section si refers to ("" if none).
fn relocSymAt(view Obj o, view List<u8> d, int si, int at) : str {
    let s = o.secs[si];
    var k = 0;
    while k < s.nrel {
        let e = o.base + s.relOff + k * 10;
        if rd32(d, e) == at {
            let x = rd32(d, e + 4);
            if x < o.syms.len() { return o.syms[x].name; }
        }
        k += 1;
    }
    ""
}

fn secNamed(view Obj o, view str name) : int {
    var i = 0;
    while i < o.secs.len() {
        if o.secs[i].name == name { return i; }
        i += 1;
    }
    -1
}

// longImports reads the imports of an archive's dlltool members (mingw's
// import libraries): a member defines __imp_X in .idata$5 and its .idata$7
// refers to the library's head, whose .idata$2 (the import descriptor)
// names, at offset 12, the symbol of the DLL's name in the tail member.
fn longImports(ref Linker l, view List<Obj> objs, view List<u8> d) {
    var defd = util.StrMap.new();   // defined symbol -> objs index
    var i = 0;
    while i < objs.len() {
        for s in objs[i].syms {
            if s.cls == CLASS_EXTERNAL && s.sec > 0 && s.name != "" && defd.get(s.name) < 0 { ref defd.put(s.name, i); }
        }
        i += 1;
    }
    for o in objs {
        let i7 = secNamed(o, ".idata$7");
        let i6 = secNamed(o, ".idata$6");
        if i7 < 0 || i6 < 0 { continue; }
        var imp = "";
        for s in o.syms {
            if s.cls == CLASS_EXTERNAL && s.sec > 0 && s.name.startsWith("__imp_") { imp = s.name.sub(6, s.name.len()); }
        }
        if imp == "" { continue; }
        // the hint/name entry: the name imported by
        let s6 = o.secs[i6];
        if s6.size < 3 { continue; }
        let byName = objlink.cstrAt(d, o.base + s6.off + 2, o.base + s6.off + s6.size);
        if byName != imp { continue; }
        let head = relocSymAt(o, d, i7, 0);
        let hi = defd.get(head);
        if hi < 0 { continue; }
        let i2 = secNamed(objs[hi], ".idata$2");
        if i2 < 0 { continue; }
        let iname = relocSymAt(objs[hi], d, i2, 12);
        let ti = defd.get(iname);
        if ti < 0 { continue; }
        var dll = "";
        for s in objs[ti].syms {
            if s.name == iname && s.sec > 0 {
                let ts = objs[ti].secs[s.sec - 1];
                dll = objlink.cstrAt(d, objs[ti].base + ts.off + s.value, objs[ti].base + ts.off + ts.size);
            }
        }
        if dll != "" { addLibDll(ref l, imp, dll); }
    }
}

// members lists an archive's objects and reads its import members.
fn members(ref Linker l, view List<u8> d, int input, view str aname) {
    var longNames = 0;
    var longEnd = 0;
    var idata = List<Obj>();
    var o = 8;
    while o + 60 <= d.len() {
        let name0 = objlink.fieldStr(d, o, 16);
        let size = objlink.parseDec(objlink.fieldStr(d, o + 48, 10));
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
            let k = objlink.parseDec(name0.sub(3, name0.len()));
            if k < 0 || k > size {
                l.err = "{aname}: malformed archive member name at {o}";
                return;
            }
            name = objlink.cstrAt(d, start, start + k);
            start += k;
            n -= k;
            if name.startsWith("__.SYMDEF") { name = ""; }
        } else if name0.startsWith("/") {
            // an offset into the long names, ending with "/\n" (GNU) or NUL (MSVC)
            let k = objlink.parseDec(name0.sub(1, name0.len()));
            if k < 0 || longNames == 0 || longNames + k >= longEnd {
                l.err = "{aname}: bad long member name {name0}";
                return;
            }
            var e = longNames + k;
            while e < longEnd && d[e] != u8(10) && d[e] != u8(0) { e += 1; }
            name = objlink.cstrAt(d, longNames + k, e);
            if name.endsWith("/") { name = name.sub(0, name.len() - 1); }
            if name == "" { name = "member{o}"; }
        } else if name0.endsWith("/") {
            name = name0.sub(0, name0.len() - 1);
        }
        if name != "" && n > 0 {
            let mname = "{aname}({name})";
            var err = "";
            if isShortImport(d, start, n) {
                shortImport(ref l, d, start, n);
            } else if isCoff(d, start, n, mname, ref err) {
                var ob = newObj(mname, input, start, n, true);
                let pe0 = parseObj(ref ob, d);
                if pe0 != "" {
                    l.err = pe0;
                    return;
                }
                if hasIdata(ob) { ref idata.push(ob); } else { ref l.objs.push(ob); }
            } else if err != "" {
                l.err = err;
                return;
            } else if isBitcode(d, start, n) {
                l.err = "{mname}: LLVM bitcode (built with -flto?); build without link-time optimization";
                return;
            } else if objlink.isElf(d, start) {
                l.err = "{mname}: an ELF object, but the executable is Windows: build it for x86_64-windows";
                return;
            } else if !name.endsWith(".def") && !name.endsWith(".res") {
                l.err = "{mname}: not a COFF object";
                return;
            }
        }
        o = start + n;
        if (o & 1) != 0 { o += 1; }
    }
    if idata.len() > 0 { longImports(ref l, idata, d); }
}

fn want(ref Linker l, view str name) {
    if l.defIdx.get(name) >= 0 || l.wanted.get(name) >= 0 { return; }
    ref l.wanted.put(name, 1);
    ref l.wantedNames.push(name);
}

fn isGlobalDef(view Sym s) : bool { s.cls == CLASS_EXTERNAL && (s.sec > 0 || (s.sec == 0 && s.value > 0)) }

// definesWanted reports whether an unloaded member defines a symbol the
// program still needs.
fn definesWanted(view Linker l, view Obj o) : bool {
    for s in o.syms {
        if isGlobalDef(s) && s.name != "" && l.wanted.get(s.name) == 1 && l.defIdx.get(s.name) < 0 { return true; }
    }
    false
}

// comdatKey is the symbol that names COMDAT section i: the first symbol
// in it after its own section symbol, else (gcc's .pdata$ and .xdata$ of
// an inline function) the section's name, as GNU ld's linkonce sections.
fn comdatKey(view Obj o, int i) : str {
    for s in o.syms {
        if s.cls != CLASS_AUX && s.sec == i + 1 && !s.secDef && s.name != "" { return s.name; }
    }
    "section {o.secs[i].name}"
}

// load takes an object into the link: its COMDAT sections, then its
// global definitions and the symbols it needs.
fn load(ref Linker l, int oi) {
    l.objs[oi].loaded = true;
    let nsec = l.objs[oi].secs.len();
    var i = 0;
    while i < nsec {
        let s = l.objs[oi].secs[i];
        if s.sel != 0 && s.sel != SEL_ASSOCIATIVE {
            let key = comdatKey(l.objs[oi], i);
            if key != "section " {
                if l.comdats.get(key) >= 0 {
                    if s.sel == SEL_NODUPLICATES {
                        l.err = "duplicate symbol {key}: {l.objs[oi].name} defines it again (COMDAT NODUPLICATES)";
                        return;
                    }
                    l.objs[oi].place[i] = DISCARDED;
                } else {
                    ref l.comdats.put(key, 1);
                }
            }
        }
        i += 1;
    }
    // associative sections go with their sections (chains too)
    var more = true;
    while more {
        more = false;
        i = 0;
        while i < nsec {
            let s = l.objs[oi].secs[i];
            if s.sel == SEL_ASSOCIATIVE && l.objs[oi].place[i] != DISCARDED && s.assoc > 0 && s.assoc <= nsec && l.objs[oi].place[s.assoc - 1] == DISCARDED {
                l.objs[oi].place[i] = DISCARDED;
                more = true;
            }
            i += 1;
        }
    }
    i = 0;
    while i < l.objs[oi].syms.len() {
        let s = l.objs[oi].syms[i];
        if s.name == "" || (s.cls != CLASS_EXTERNAL && s.cls != CLASS_WEAK_EXTERNAL) {
            i += 1;
            continue;
        }
        if s.cls == CLASS_WEAK_EXTERNAL {
            // the default counts when nothing else defines the name
            if l.defIdx.get(s.name) < 0 {
                ref l.defIdx.put(s.name, l.defs.len());
                ref l.defs.push(Def { obj: oi, sym: i, weak: true, common: false });
            }
            i += 1;
            continue;
        }
        if s.sec == SYM_UNDEFINED && s.value == 0 {
            want(ref l, s.name);
            if s.name.startsWith("__imp_") { want(ref l, s.name.sub(6, s.name.len())); }
            i += 1;
            continue;
        }
        if s.sec < 0 {
            // an absolute global: not linked; a reference to it is an import
            i += 1;
            continue;
        }
        if s.sec > 0 && (s.sec > nsec || l.objs[oi].place[s.sec - 1] == DISCARDED) {
            i += 1;
            continue;
        }
        let common = s.sec == SYM_UNDEFINED;
        let have = l.defIdx.get(s.name);
        if have < 0 {
            ref l.defIdx.put(s.name, l.defs.len());
            ref l.defs.push(Def { obj: oi, sym: i, weak: false, common: common });
        } else {
            let h = l.defs[have];
            if h.obj < 0 {
                if !common {
                    l.err = "duplicate symbol {s.name}: defined by the Bismuth program and by {l.objs[oi].name}";
                    return;
                }
            } else if h.weak {
                l.defs[have] = Def { obj: oi, sym: i, weak: false, common: common };
            } else if h.common && common {
                if s.value > l.objs[h.obj].syms[h.sym].value { l.defs[have] = Def { obj: oi, sym: i, weak: false, common: true }; }
            } else if h.common && !common {
                l.defs[have] = Def { obj: oi, sym: i, weak: false, common: false };
            } else if !common {
                l.err = "duplicate symbol {s.name}: defined by {l.objs[h.obj].name} and {l.objs[oi].name}";
                return;
            }
        }
        i += 1;
    }
}

fn isPdata(view str n) : bool { n == ".pdata" || n.startsWith(".pdata$") || n.startsWith(".pdata.") }
fn isTls(view str n) : bool { n == ".tls" || n.startsWith(".tls$") || n.startsWith(".tls.") }
fn isCtors(view str n) : bool { n == ".ctors" || n.startsWith(".ctors.") || n.startsWith(".CRT$XC") || n.startsWith(".CRT$XI") }
fn isTlsCallbacks(view str n) : bool { n.startsWith(".CRT$XL") }

// sectionKind is where a linked object section goes, or NO_PLACE for one
// left out; it sets err for one that cannot be linked.
fn sectionKind(view Obj o, int i, bool hasAbs, ref str err) : int {
    let s = o.secs[i];
    if (s.chars & (SCN_LNK_REMOVE | SCN_LNK_INFO | SCN_DISCARDABLE)) != 0 { return NO_PLACE; }
    let n = s.name;
    if n.startsWith(".debug") || n == ".drectve" || n == ".llvm_addrsig" || n.startsWith(".note") || n == ".eh_frame" { return NO_PLACE; }
    if isPdata(n) { return PENDING; }
    if isTls(n) { return pe.TLS; }
    if n == ".dtors" || n.startsWith(".dtors.") || n.startsWith(".CRT$XP") || n.startsWith(".CRT$XT") {
        if s.size > 0 { err = "{o.name}: static destructors and terminators ({n}) are not supported"; }
        return NO_PLACE;
    }
    if (s.chars & (SCN_CNT_CODE | SCN_EXECUTE)) != 0 { return elf.TEXT; }
    if (s.chars & SCN_CNT_UNINIT) != 0 { return elf.BSS; }
    if (s.chars & SCN_WRITE) != 0 { return elf.DATA; }
    if hasAbs { return elf.RELRO; }
    elf.RODATA
}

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
    ref l.used.put(name, 1);
    ref l.pIdx.put(name, p.symName.len());
    ref p.addSymbol(name, sec, off, size, func, false);
}

fn copyInto(ref List<u8> to, view List<u8> d, int o, int n, bool zero) {
    var k = 0;
    while k < n {
        if zero { ref to.push(u8(0)); } else { ref to.push(d[o + k]); }
        k += 1;
    }
}

// place appends a linked section's contents to where it goes and names
// its start.
fn place(ref Linker l, ref elf.Program p, ref pe.Extra x, int oi, int i, int kind, view List<u8> d) {
    let s = l.objs[oi].secs[i];
    let align = maxi(s.align, 1);
    let src = l.objs[oi].base + s.off;
    let zero = (s.chars & SCN_CNT_UNINIT) != 0;
    var off = 0;
    if kind == elf.TEXT {
        objlink.pad(ref p.text, align);
        if align > 16 && align > p.textAlign { p.textAlign = align; }
        off = p.text.len();
        copyInto(ref p.text, d, src, s.size, zero);
    } else if kind == elf.RODATA {
        objlink.pad(ref p.rodata, align);
        p.rodataAlign = maxi(p.rodataAlign, align);
        off = p.rodata.len();
        copyInto(ref p.rodata, d, src, s.size, zero);
    } else if kind == elf.RELRO {
        objlink.pad(ref p.relro, align);
        p.relroAlign = maxi(p.relroAlign, align);
        off = p.relro.len();
        copyInto(ref p.relro, d, src, s.size, zero);
    } else if kind == elf.DATA {
        objlink.pad(ref p.data, align);
        p.dataAlign = maxi(p.dataAlign, align);
        off = p.data.len();
        copyInto(ref p.data, d, src, s.size, zero);
    } else if kind == pe.PDATA {
        objlink.pad(ref x.pdata, 4);
        off = x.pdata.len();
        copyInto(ref x.pdata, d, src, s.size, zero);
    } else if kind == pe.TLS {
        objlink.pad(ref x.tls, align);
        x.tlsAlign = maxi(x.tlsAlign, align);
        x.hasTls = true;
        off = x.tls.len();
        copyInto(ref x.tls, d, src, s.size, zero);
    } else {
        p.bssSize = (p.bssSize + align - 1) / align * align;
        p.bssAlign = maxi(p.bssAlign, align);
        off = p.bssSize;
        p.bssSize += s.size;
    }
    l.objs[oi].place[i] = kind;
    l.objs[oi].placeOff[i] = off;
    let name = uniqueName(ref l, "{objlink.baseName(l.objs[oi].name)}({s.name})");
    l.objs[oi].secSym[i] = name;
    addSym(ref l, ref p, name, kind, off, s.size, false);
}

fn pushBytes(ref List<u8> b, view List<int> xs) {
    for v in xs { ref b.push(u8(v)); }
}

// synth makes the helpers C compilers expect from their static runtimes
// (libgcc, compiler-rt, mingw's libmingwex and libucrt, the MSVC CRT)
// that still are wanted: the stack probes (rax bytes below rsp, a page at
// a time, as Windows grows the stack only through its guard page),
// _fltused, the /GS cookie and its check, a __GSHandlerCheck that leaves
// exceptions to the next handler, the printf family (stdioWrappers) and
// _tls_index.
fn synth(ref Linker l, ref elf.Program p, bool tls) {
    var needChk = false;
    for n in ["___chkstk_ms", "__chkstk"] {
        if l.wanted.get(n) >= 0 && l.defIdx.get(n) < 0 { needChk = true; }
    }
    if needChk {
        objlink.pad(ref p.text, 16);
        let off = p.text.len();
        pushBytes(ref p.text, [81, 80, 72, 61, 0, 16, 0, 0, 72, 141, 76, 36, 24, 114, 25, 72, 129, 233, 0, 16, 0, 0, 72, 131, 9, 0, 72, 45, 0, 16, 0, 0,
            72, 61, 0, 16, 0, 0, 119, 231, 72, 41, 193, 72, 131, 9, 0, 88, 89, 195]);
        for n in ["___chkstk_ms", "__chkstk"] {
            if l.wanted.get(n) >= 0 && l.defIdx.get(n) < 0 { synthDef(ref l, ref p, n, elf.TEXT, off, p.text.len() - off, true); }
        }
    }
    if l.wanted.get("_fltused") >= 0 && l.defIdx.get("_fltused") < 0 {
        objlink.pad(ref p.data, 4);
        synthDef(ref l, ref p, "_fltused", elf.DATA, p.data.len(), 4, false);
        pushBytes(ref p.data, [117, 152, 0, 0]);
    }
    let cookieWanted = l.wanted.get("__security_check_cookie") >= 0 && l.defIdx.get("__security_check_cookie") < 0;
    if (l.wanted.get("__security_cookie") >= 0 || cookieWanted) && l.defIdx.get("__security_cookie") < 0 {
        objlink.pad(ref p.data, 8);
        synthDef(ref l, ref p, "__security_cookie", elf.DATA, p.data.len(), 8, false);
        pushBytes(ref p.data, [50, 162, 223, 45, 153, 43, 0, 0]);
    }
    if cookieWanted {
        // cmp rcx, [rip+__security_cookie]; jne 1f; ret; 1: int3
        objlink.pad(ref p.text, 16);
        let off = p.text.len();
        pushBytes(ref p.text, [72, 59, 13, 0, 0, 0, 0, 117, 1, 195, 204]);
        ref p.textRelocs.push(x86.Reloc { off: off + 3, kind: x86.REL_PC32, sym: "__security_cookie", addend: -4 });
        synthDef(ref l, ref p, "__security_check_cookie", elf.TEXT, off, 11, true);
    }
    for n in ["__security_init_cookie", "__GSHandlerCheck"] {
        if l.wanted.get(n) >= 0 && l.defIdx.get(n) < 0 {
            // mov eax, 1 (ExceptionContinueSearch); ret
            objlink.pad(ref p.text, 16);
            let off = p.text.len();
            pushBytes(ref p.text, [184, 1, 0, 0, 0, 195]);
            synthDef(ref l, ref p, n, elf.TEXT, off, 6, true);
        }
    }
    stdioWrappers(ref l, ref p);
    if (tls || l.wanted.get("_tls_index") >= 0) && l.defIdx.get("_tls_index") < 0 {
        objlink.pad(ref p.data, 4);
        synthDef(ref l, ref p, "_tls_index", elf.DATA, p.data.len(), 4, false);
        pushBytes(ref p.data, [0, 0, 0, 0]);
    }
}

// The UCRT's printf family is inline functions in its headers around
// __stdio_common_vsprintf and the like, which ucrtbase.dll exports;
// mingw-w64's headers declare them as functions that its static libucrt.a
// and libmingwex.a define (and libstdc++'s select mingw's __mingw_
// versions). bic links neither, so it makes them: shapes of stub, each
// calling its __stdio_common_ function through the IAT (and
// __acrt_iob_func(1) for stdout). Assembled from:
//
//	snprintf:  spill rcx..r9 to the home area; sub rsp, 56; va = the
//	           first variadic argument's home; [rsp+40] = va;
//	           [rsp+32] = 0 (locale); r9 = fmt; r8 = n; rdx = buf;
//	           ecx = options; call [__stdio_common_vsprintf]; add rsp, 56
//	sprintf:   the same with n = -1 (and sscanf with __stdio_common_vsscanf)
//	fprintf:   vfprintf(0, file, fmt, 0, va)
//	printf:    vfprintf(0, __acrt_iob_func(1), fmt, 0, va)
//	v*:        the same with the caller's va_list
const SH_SNPRINTF = 0;
const SH_SPRINTF = 1;
const SH_FPRINTF = 2;
const SH_PRINTF = 3;
const SH_VSNPRINTF = 4;
const SH_VSPRINTF = 5;
const SH_VFPRINTF = 6;
const SH_VPRINTF = 7;

fn stdioShape(int sh) : List<int> {
    if sh == SH_SNPRINTF {
        return [72, 137, 76, 36, 8, 72, 137, 84, 36, 16, 76, 137, 68, 36, 24, 76, 137, 76, 36, 32, 72, 131, 236, 56, 72, 141, 68, 36, 88, 72, 137, 68,
            36, 40, 72, 199, 68, 36, 32, 0, 0, 0, 0, 77, 137, 193, 73, 137, 208, 72, 137, 202, 185, 2, 0, 0, 0, 255, 21, 0, 0, 0, 0, 72, 131, 196, 56, 195];
    }
    if sh == SH_SPRINTF {
        return [72, 137, 76, 36, 8, 72, 137, 84, 36, 16, 76, 137, 68, 36, 24, 76, 137, 76, 36, 32, 72, 131, 236, 56, 72, 141, 68, 36, 80, 72, 137, 68,
            36, 40, 72, 199, 68, 36, 32, 0, 0, 0, 0, 73, 137, 209, 73, 199, 192, 255, 255, 255, 255, 72, 137, 202, 49, 201, 255, 21, 0, 0, 0, 0, 72, 131,
            196, 56, 195];
    }
    if sh == SH_FPRINTF {
        return [72, 137, 76, 36, 8, 72, 137, 84, 36, 16, 76, 137, 68, 36, 24, 76, 137, 76, 36, 32, 72, 131, 236, 56, 72, 141, 68, 36, 80, 72, 137, 68,
            36, 32, 69, 49, 201, 73, 137, 208, 72, 137, 202, 49, 201, 255, 21, 0, 0, 0, 0, 72, 131, 196, 56, 195];
    }
    if sh == SH_PRINTF {
        return [72, 137, 76, 36, 8, 72, 137, 84, 36, 16, 76, 137, 68, 36, 24, 76, 137, 76, 36, 32, 72, 131, 236, 56, 185, 1, 0, 0, 0, 255, 21, 0, 0,
            0, 0, 72, 137, 194, 76, 139, 68, 36, 64, 72, 141, 68, 36, 72, 72, 137, 68, 36, 32, 69, 49, 201, 49, 201, 255, 21, 0, 0, 0, 0, 72, 131, 196,
            56, 195];
    }
    if sh == SH_VSNPRINTF {
        return [72, 131, 236, 56, 76, 137, 76, 36, 40, 72, 199, 68, 36, 32, 0, 0, 0, 0, 77, 137, 193, 73, 137, 208, 72, 137, 202, 185, 2, 0, 0, 0, 255,
            21, 0, 0, 0, 0, 72, 131, 196, 56, 195];
    }
    if sh == SH_VSPRINTF {
        return [72, 131, 236, 56, 76, 137, 68, 36, 40, 72, 199, 68, 36, 32, 0, 0, 0, 0, 73, 137, 209, 73, 199, 192, 255, 255, 255, 255, 72, 137, 202,
            49, 201, 255, 21, 0, 0, 0, 0, 72, 131, 196, 56, 195];
    }
    if sh == SH_VFPRINTF {
        return [72, 131, 236, 56, 76, 137, 68, 36, 32, 69, 49, 201, 73, 137, 208, 72, 137, 202, 49, 201, 255, 21, 0, 0, 0, 0, 72, 131, 196, 56, 195];
    }
    [72, 137, 76, 36, 8, 72, 137, 84, 36, 16, 72, 131, 236, 56, 185, 1, 0, 0, 0, 255, 21, 0, 0, 0, 0, 72, 137, 194, 76, 139, 68, 36, 64, 72, 139, 68,
        36, 72, 72, 137, 68, 36, 32, 69, 49, 201, 49, 201, 255, 21, 0, 0, 0, 0, 72, 131, 196, 56, 195]
}

// stdioCalls are the offsets of a shape's IAT operands: the
// __stdio_common_ function's, and for printf and vprintf first
// __acrt_iob_func's. stdioOpts is where the options immediate is, -1 if 0.
fn stdioCall(int sh) : int {
    let at = [59, 60, 47, 60, 34, 35, 22, 50];
    at[sh]
}

fn stdioIob(int sh) : int {
    if sh == SH_PRINTF { return 31; }
    if sh == SH_VPRINTF { return 21; }
    -1
}

fn stdioOpts(int sh) : int {
    if sh == SH_SNPRINTF { return 53; }
    if sh == SH_VSNPRINTF { return 28; }
    -1
}

// stdioWrappers makes the printf family members still wanted.
fn stdioWrappers(ref Linker l, ref elf.Program p) {
    let names = ["snprintf", "__mingw_snprintf", "_snprintf", "sprintf", "__mingw_sprintf", "sscanf", "__mingw_sscanf", "fprintf", "__mingw_fprintf",
        "printf", "__mingw_printf", "vsnprintf", "__mingw_vsnprintf", "_vsnprintf", "vsprintf", "__mingw_vsprintf", "vsscanf", "__mingw_vsscanf",
        "vfprintf", "__mingw_vfprintf", "vprintf", "__mingw_vprintf"];
    let shapes = [SH_SNPRINTF, SH_SNPRINTF, SH_SNPRINTF, SH_SPRINTF, SH_SPRINTF, SH_SPRINTF, SH_SPRINTF, SH_FPRINTF, SH_FPRINTF, SH_PRINTF, SH_PRINTF,
        SH_VSNPRINTF, SH_VSNPRINTF, SH_VSNPRINTF, SH_VSPRINTF, SH_VSPRINTF, SH_VSPRINTF, SH_VSPRINTF, SH_VFPRINTF, SH_VFPRINTF, SH_VPRINTF, SH_VPRINTF];
    var i = 0;
    while i < names.len {
        let n = names[i];
        if l.wanted.get(n) >= 0 && l.defIdx.get(n) < 0 {
            let sh = shapes[i];
            var code = stdioShape(sh);
            // _snprintf and _vsnprintf: the legacy result (-1 when cut short)
            if n == "_snprintf" || n == "_vsnprintf" { code[stdioOpts(sh)] = 1; }
            let scan = n.contains("scanf");
            var target = if sh == SH_SNPRINTF || sh == SH_SPRINTF || sh == SH_VSNPRINTF || sh == SH_VSPRINTF { "__stdio_common_vsprintf" } else { "__stdio_common_vfprintf" };
            if scan { target = "__stdio_common_vsscanf"; }
            objlink.pad(ref p.text, 16);
            let off = p.text.len();
            for b in code { ref p.text.push(u8(b)); }
            ref p.textRelocs.push(x86.Reloc { off: off + stdioCall(sh), kind: x86.REL_GOTPC32, sym: target, addend: -4 });
            if stdioIob(sh) >= 0 { ref p.textRelocs.push(x86.Reloc { off: off + stdioIob(sh), kind: x86.REL_GOTPC32, sym: "__acrt_iob_func", addend: -4 }); }
            synthDef(ref l, ref p, n, elf.TEXT, off, code.len(), true);
        }
        i += 1;
    }
}

fn synthDef(ref Linker l, ref elf.Program p, str name, int sec, int off, int size, bool func) {
    ref l.defIdx.put(name, l.defs.len());
    ref l.defs.push(Def { obj: -2, sym: -1, weak: false, common: false });
    addSym(ref l, ref p, name, sec, off, size, func);
}

// guessDll is the DLL an import nothing else names comes from: Win32's
// functions are named in PascalCase, the C runtime's in lower case or
// with a leading underscore; a few well-known exceptions go elsewhere.
fn guessDll(view str s) : str {
    for n in ["timeGetTime", "timeBeginPeriod", "timeEndPeriod", "timeGetDevCaps"] {
        if s == n { return "winmm.dll"; }
    }
    for n in ["accept", "bind", "closesocket", "connect", "freeaddrinfo", "getaddrinfo", "gethostbyname", "gethostname", "getnameinfo",
        "getpeername", "getsockname", "getsockopt", "htonl", "htons", "inet_addr", "inet_ntoa", "inet_ntop", "inet_pton", "ioctlsocket",
        "listen", "ntohl", "ntohs", "recv", "recvfrom", "select", "send", "sendto", "setsockopt", "shutdown", "socket"] {
        if s == n { return "ws2_32.dll"; }
    }
    if s.startsWith("WSA") || s.startsWith("__WSA") { return "ws2_32.dll"; }
    if s == "__C_specific_handler" || s.startsWith("Nt") || s.startsWith("Zw") { return "ntdll.dll"; }
    if s.startsWith("Rtl") {
        for n in ["RtlCaptureContext", "RtlCaptureStackBackTrace", "RtlLookupFunctionEntry", "RtlVirtualUnwind", "RtlUnwind", "RtlUnwindEx",
            "RtlAddFunctionTable", "RtlDeleteFunctionTable", "RtlInstallFunctionTableCallback", "RtlRestoreContext", "RtlPcToFileHeader",
            "RtlRaiseException"] {
            if s == n { return "kernel32.dll"; }
        }
        return "ntdll.dll";
    }
    if s.startsWith("Reg") || s.startsWith("CryptAcquireContext") || s == "CryptGenRandom" || s == "CryptReleaseContext" || s == "SystemFunction036" ||
        s == "OpenProcessToken" || s == "OpenThreadToken" || s == "GetTokenInformation" || s == "AdjustTokenPrivileges" ||
        s.startsWith("LookupPrivilegeValue") || s.startsWith("GetUserName") || s.startsWith("ConvertSidToStringSid") {
        return "advapi32.dll";
    }
    if s.startsWith("BCrypt") { return "bcrypt.dll"; }
    if s.startsWith("MessageBox") || s.startsWith("wsprintf") || s.startsWith("wvsprintf") { return "user32.dll"; }
    for n in ["CoInitialize", "CoInitializeEx", "CoUninitialize", "CoCreateInstance", "CoTaskMemAlloc", "CoTaskMemFree", "CoTaskMemRealloc",
        "CoCreateGuid", "StringFromGUID2", "CLSIDFromString"] {
        if s == n { return "ole32.dll"; }
    }
    if s.startsWith("SH") && s.len() > 2 && s.byteAt(2) >= u8(65) && s.byteAt(2) <= u8(90) { return "shell32.dll"; }
    if s.startsWith("lstr") { return "kernel32.dll"; }
    if s.len() > 0 && s.byteAt(0) >= u8(65) && s.byteAt(0) <= u8(90) { return "kernel32.dll"; }
    pe.CRT
}

// dllFor is the DLL linked C code imports a symbol from (the Bismuth
// program's own imports keep their libraries in pe).
fn dllFor(view Linker l, view str s) : str {
    let i = l.libDll.get(s);
    if i >= 0 { return l.libDlls[i]; }
    guessDll(s)
}

// isCxxName reports whether s is a GNU (Itanium ABI) C++ mangled name,
// _Z..., which no DLL bic guesses exports (ucrtbase.dll exports a few of
// MSVC's ?... names, so those are left to the import).
fn isCxxName(view str s) : bool { s.startsWith("_Z") }

// checkImport records an import of s, which where needs, that no import
// library names and that is a C++ name: nothing provides it (link reports
// them all at the end).
fn checkImport(ref Linker l, view str s, view str where) {
    if l.libDll.get(s) >= 0 || !isCxxName(s) || l.undefIdx.get(s) >= 0 { return; }
    ref l.undefIdx.put(s, 1);
    ref l.undef.push("{s} (needed by {where})");
}

// resolve says what a global name refers to.
fn resolve(view Linker l, view str name0) : Target {
    var name = "{name0}";
    var hops = 0;
    loop {
        let a = l.aliasIdx.get(name);
        if a < 0 || hops > 16 { break; }
        name = l.aliasTo[a];
        hops += 1;
    }
    if l.defIdx.get(name) >= 0 || pe.isImageBase(name) { return Target { kind: T_DEF, sym: name, addend: 0 }; }
    if l.nulls.get(name) >= 0 { return Target { kind: T_NULL, sym: name, addend: 0 }; }
    if name.startsWith("__imp_") {
        let x = name.sub(6, name.len());
        return Target { kind: T_IMPGOT, sym: x, addend: 0 };
    }
    Target { kind: T_IMPORT, sym: name, addend: 0 }
}

// target resolves symbol si of object oi, a relocation's.
fn target(ref Linker l, int oi, int si) : Target {
    if si >= l.objs[oi].syms.len() || l.objs[oi].syms[si].cls == CLASS_AUX {
        l.err = "{l.objs[oi].name}: relocation against symbol {si}, which does not exist";
        return Target { kind: T_NULL, sym: "", addend: 0 };
    }
    let s = l.objs[oi].syms[si];
    if s.cls == CLASS_EXTERNAL || s.cls == CLASS_WEAK_EXTERNAL {
        if s.name == "" {
            l.err = "{l.objs[oi].name}: relocation against a global symbol with no name";
            return Target { kind: T_NULL, sym: "", addend: 0 };
        }
        return resolve(l, s.name);
    }
    // a local symbol: a place in one of the object's sections
    if s.sec == SYM_ABSOLUTE && s.value == 0 { return Target { kind: T_NULL, sym: s.name, addend: 0 }; }
    if s.sec <= 0 || s.sec > l.objs[oi].place.len() {
        l.err = "{l.objs[oi].name}: relocation against local symbol {s.name} of section {s.sec}";
        return Target { kind: T_NULL, sym: "", addend: 0 };
    }
    let pl = l.objs[oi].place[s.sec - 1];
    if pl == NO_PLACE || pl == DISCARDED {
        l.err = "{l.objs[oi].name}: relocation against {s.name} in section {l.objs[oi].secs[s.sec - 1].name}, which is not linked";
        return Target { kind: T_NULL, sym: "", addend: 0 };
    }
    Target { kind: T_DEF, sym: l.objs[oi].secSym[s.sec - 1], addend: s.value }
}

// stub returns the stub through which code calls (or takes the address
// of) an imported function: jmp *IAT(sym)(%rip).
fn stub(ref Linker l, ref elf.Program p, ref pe.Extra x, view str sym) : str {
    if objlink.isLibgcc(sym) || sym == "__emutls_get_address" {
        l.err = "{sym} is a helper in the C compiler's runtime library (libgcc or compiler-rt), which bic does not link{if sym == "__emutls_get_address" { " (gcc's emulated thread-locals: build with clang or zig cc, whose thread-locals are native)" } else { "" }}";
        return "";
    }
    ref x.setImport(sym, dllFor(l, sym));
    let name = "{sym}@thunk";
    if l.stubIdx.get(sym) >= 0 { return name; }
    ref l.stubIdx.put(sym, 1);
    objlink.pad(ref p.text, 16);
    let off = p.text.len();
    pushBytes(ref p.text, [255, 37, 0, 0, 0, 0]);
    ref p.textRelocs.push(x86.Reloc { off: off + 2, kind: x86.REL_GOTPC32, sym: "{sym}", addend: -4 });
    addSym(ref l, ref p, name, elf.TEXT, off, 6, true);
    name
}

// direct is the Program symbol for an address of target tg (a stub for an
// imported function, a trap for an undefined weak one), or "" with err
// set. An absolute address of an undefined weak symbol is null instead
// (zeroAt).
fn direct(ref Linker l, ref elf.Program p, ref pe.Extra x, view Target tg, view str where) : str {
    if tg.kind == T_DEF { return tg.sym; }
    if tg.kind == T_IMPORT {
        checkImport(ref l, tg.sym, where);
        let st = stub(ref l, ref p, ref x, tg.sym);
        if st == "" { l.err = "{where}: {l.err}"; }
        return st;
    }
    if tg.kind == T_IMPGOT {
        l.err = "{where}: the address of __imp_{tg.sym} (an import's IAT slot) is only supported in code, as a PC-relative operand";
        return "";
    }
    // an undefined weak function's call or jump, which code reaches only
    // after checking its address for null: a trap
    let name = "__bic_weak_null";
    if l.used.get(name) < 0 {
        objlink.pad(ref p.text, 16);
        let off = p.text.len();
        pushBytes(ref p.text, [15, 11]);
        addSym(ref l, ref p, name, elf.TEXT, off, 2, true);
    }
    name
}

// zeroAt clears n bytes at off of a linked section (a pointer to an
// undefined weak symbol stays null).
fn zeroAt(ref elf.Program p, ref pe.Extra x, int kind, int off, int n) {
    var k = 0;
    while k < n {
        if kind == elf.TEXT { p.text[off + k] = u8(0); }
        else if kind == elf.RODATA { p.rodata[off + k] = u8(0); }
        else if kind == elf.RELRO { p.relro[off + k] = u8(0); }
        else if kind == elf.DATA { p.data[off + k] = u8(0); }
        else if kind == pe.TLS { x.tls[off + k] = u8(0); }
        else if kind == pe.PDATA { x.pdata[off + k] = u8(0); }
        k += 1;
    }
}

// symbolAt is a Program symbol at target tg's address (made for one at an
// offset), for the constructor lists.
fn symbolAt(ref Linker l, ref elf.Program p, ref pe.Extra x, view Target tg, int addend, view str where) : str {
    let s = direct(ref l, ref p, ref x, tg, where);
    if s == "" || tg.addend + addend == 0 { return s; }
    let i = l.pIdx.get(s);
    if i < 0 {
        l.err = "{where}: constructor {s} is not a linked symbol";
        return "";
    }
    let name = uniqueName(ref l, "{s}+{tg.addend + addend}");
    addSym(ref l, ref p, name, p.symSection[i], p.symOff[i] + tg.addend + addend, 0, true);
    name
}

fn relocName(int t) : str {
    let names = ["ABSOLUTE", "ADDR64", "ADDR32", "ADDR32NB", "REL32", "REL32_1", "REL32_2", "REL32_3", "REL32_4", "REL32_5", "SECTION", "SECREL",
        "SECREL7", "TOKEN", "SREL32", "PAIR", "SSPAN32"];
    if t >= 0 && t < names.len { return "IMAGE_REL_AMD64_{names[t]}"; }
    "IMAGE_REL_AMD64 type {t}"
}

// relocate turns the relocations of linked section si of object oi into
// the Program's and the Extra's.
fn relocate(ref Linker l, ref elf.Program p, ref pe.Extra x, int oi, int si, view List<u8> d, int seq) {
    let s = l.objs[oi].secs[si];
    let kind = l.objs[oi].place[si];
    let base = l.objs[oi].placeOff[si];
    let raw = l.objs[oi].base + s.off;
    let zero = (s.chars & SCN_CNT_UNINIT) != 0;
    let ctor = isCtors(s.name);
    let tlsCb = isTlsCallbacks(s.name);
    var k = 0;
    while k < s.nrel {
        let e = l.objs[oi].base + s.relOff + k * 10;
        let off = rd32(d, e);
        let symi = rd32(d, e + 4);
        let t = rd16(d, e + 8);
        k += 1;
        if t == R_ABSOLUTE { continue; }
        let where = "{l.objs[oi].name}({s.name}+{off})";
        let width = if t == R_ADDR64 { 8 } else if t == R_SECTION { 2 } else { 4 };
        if off < 0 || off + width > s.size {
            l.err = "{where}: relocation outside the section";
            return;
        }
        if zero || kind == elf.BSS {
            l.err = "{where}: relocation in zero-filled section {s.name}";
            return;
        }
        let at = base + off;
        // COFF keeps addends in place
        var inl = 0;
        if t == R_ADDR64 { inl = rd64(d, raw + off); }
        else if t == R_SECTION { inl = 0; }
        else { inl = sx32(rd32(d, raw + off)); }
        let tg = target(ref l, oi, symi);
        if l.err != "" { return; }
        if t >= R_REL32 && t <= R_REL32_5 {
            // S + inl - (P + 4 + n), where n is how far the field ends before the instruction
            let adj = inl - 4 - (t - R_REL32);
            if kind == elf.TEXT && tg.kind == T_IMPGOT {
                ref p.textRelocs.push(x86.Reloc { off: at, kind: x86.REL_GOTPC32, sym: tg.sym, addend: adj });
                if l.defIdx.get(tg.sym) < 0 {
                    checkImport(ref l, tg.sym, where);
                    ref x.setImport(tg.sym, dllFor(l, tg.sym));
                }
                continue;
            }
            let sym = direct(ref l, ref p, ref x, tg, where);
            if sym == "" { return; }
            if kind == elf.TEXT {
                ref p.textRelocs.push(x86.Reloc { off: at, kind: x86.REL_PC32, sym: sym, addend: tg.addend + adj });
            } else if kind == pe.TLS || kind == pe.PDATA {
                l.err = "{where}: PC-relative relocation in {s.name}";
                return;
            } else {
                ref p.addXReloc(kind, at, elf.XR_PC32, sym, tg.addend + adj);
            }
            continue;
        }
        if t == R_ADDR64 {
            if tg.kind == T_NULL {
                zeroAt(ref p, ref x, kind, at, 8);
                continue;
            }
            let sym = if ctor || tlsCb { symbolAt(ref l, ref p, ref x, tg, inl, where) } else { direct(ref l, ref p, ref x, tg, where) };
            if sym == "" { return; }
            // symbolAt's symbol is at the address itself
            var addend = tg.addend + inl;
            if ctor || tlsCb {
                let c = Ctor { sec: s.name, seq: seq * 65536 + off, sym: sym };
                if ctor { ref l.ctors.push(c); } else { ref l.tlsCbs.push(c); }
                addend = 0;
            }
            if kind == elf.RELRO || kind == elf.DATA {
                ref p.addDataReloc(kind, at, sym, addend);
            } else {
                ref x.addReloc(kind, at, pe.XK_ADDR64, sym, addend);
            }
            continue;
        }
        if t == R_ADDR32NB || t == R_SECREL || t == R_SECTION {
            if tg.kind == T_NULL {
                zeroAt(ref p, ref x, kind, at, width);
                continue;
            }
            let sym = direct(ref l, ref p, ref x, tg, where);
            if sym == "" { return; }
            let xk = if t == R_ADDR32NB { pe.XK_ADDR32NB } else if t == R_SECREL { pe.XK_SECREL } else { pe.XK_SECTION };
            if xk != pe.XK_ADDR32NB && pe.isImageBase(sym) {
                l.err = "{where}: {relocName(t)} against {sym}";
                return;
            }
            ref x.addReloc(kind, at, xk, sym, tg.addend + inl);
            continue;
        }
        if t == R_ADDR32 {
            l.err = "{where}: a 32-bit absolute address of {tg.sym} (IMAGE_REL_AMD64_ADDR32): the executable is relocatable and above 4 GB; build it without -mcmodel=small absolute addressing";
            return;
        }
        l.err = "{where}: relocation {relocName(t)} against {tg.sym} is not supported";
        return;
    }
}

// sortCtors orders constructors by section name, then by object and
// offset.
fn sortCtors(ref List<Ctor> cs) {
    var i = 1;
    while i < cs.len() {
        let c = cs[i];
        var j = i;
        while j > 0 && (pe.strLess(c.sec, cs[j - 1].sec) || (c.sec == cs[j - 1].sec && c.seq < cs[j - 1].seq)) {
            cs[j] = cs[j - 1];
            j -= 1;
        }
        cs[j] = c;
        i += 1;
    }
}

// link merges the objects and archives into p, and what p cannot hold
// into x; it returns "" or the error.
fn link(ref elf.Program p, ref pe.Extra x, view List<objlink.Input> ins) : str {
    var l = Linker {
        objs: List<Obj>(), defIdx: util.StrMap.new(), defs: List<Def>(), wanted: util.StrMap.new(), wantedNames: List<str>(), comdats: util.StrMap.new(),
        used: util.StrMap.new(), pIdx: util.StrMap.new(), stubIdx: util.StrMap.new(), nulls: util.StrMap.new(), aliasIdx: util.StrMap.new(),
        aliasTo: List<str>(), libDll: util.StrMap.new(), libDlls: List<str>(), ctors: List<Ctor>(), tlsCbs: List<Ctor>(),
        undefIdx: util.StrMap.new(), undef: List<str>(), err: "",
    };
    // Bismuth's definitions, and the names its code imports
    var i = 0;
    while i < p.symName.len() {
        let n = p.symName[i];
        ref l.used.put(n, 1);
        ref l.pIdx.put(n, i);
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
        var err = "";
        if objlink.isArchive(d) {
            members(ref l, d, i, ins[i].name);
        } else if objlink.isThinArchive(d) {
            return "{ins[i].name}: thin archives are not supported; make a regular one";
        } else if isShortImport(d, 0, d.len()) {
            shortImport(ref l, d, 0, d.len());
        } else if isCoff(d, 0, d.len(), ins[i].name, ref err) {
            var o = newObj(ins[i].name, i, 0, d.len(), ins[i].lazy);
            let pe0 = parseObj(ref o, d);
            if pe0 != "" { return pe0; }
            ref l.objs.push(o);
        } else if err != "" {
            return err;
        } else if objlink.isElf(d, 0) {
            return "{ins[i].name}: an ELF object, but the executable is Windows: build it for x86_64-windows (a COFF .obj)";
        } else if isBitcode(d, 0, d.len()) {
            return "{ins[i].name}: LLVM bitcode (built with -flto?); build without link-time optimization";
        } else {
            return "{ins[i].name}: not a COFF object or archive";
        }
        if l.err != "" { return l.err; }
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
    var anyTls = false;
    for o in l.objs {
        if o.loaded {
            var k = 0;
            while k < o.secs.len() {
                if isTls(o.secs[k].name) && o.place[k] != DISCARDED && o.secs[k].size > 0 { anyTls = true; }
                k += 1;
            }
        }
    }
    synth(ref l, ref p, anyTls);

    // sections; .pdata last, in one run (the exception directory)
    var pending = List<int>();
    i = 0;
    while i < l.objs.len() {
        if !l.objs[i].loaded {
            i += 1;
            continue;
        }
        let d = ins[l.objs[i].input].data;
        let nsec = l.objs[i].secs.len();
        // which sections hold absolute pointers
        var hasAbs = util.bools(nsec, false);
        var k = 0;
        while k < nsec {
            let s = l.objs[i].secs[k];
            var j = 0;
            while j < s.nrel {
                if rd16(d, l.objs[i].base + s.relOff + j * 10 + 8) == R_ADDR64 { hasAbs[k] = true; }
                j += 1;
            }
            k += 1;
        }
        k = 0;
        while k < nsec {
            if l.objs[i].place[k] != DISCARDED {
                var err = "";
                let kind = sectionKind(l.objs[i], k, hasAbs[k], ref err);
                if err != "" { return err; }
                if kind == PENDING {
                    l.objs[i].place[k] = PENDING;
                    ref pending.push(i);
                    ref pending.push(k);
                } else if kind != NO_PLACE {
                    place(ref l, ref p, ref x, i, k, kind, d);
                }
            }
            k += 1;
        }
        i += 1;
    }
    i = 0;
    while i < pending.len() {
        let oi = pending[i];
        let k = pending[i + 1];
        let s = l.objs[oi].secs[k];
        if s.size % 12 != 0 { return "{l.objs[oi].name}: {s.name} is not a whole number of RUNTIME_FUNCTION entries"; }
        let d = ins[l.objs[oi].input].data;
        place(ref l, ref p, ref x, oi, k, pe.PDATA, d);
        i += 2;
    }

    // global symbols: the objects' definitions, tentative ones in bss,
    // weak externals at their defaults
    i = 0;
    while i < l.defs.len() {
        let df = l.defs[i];
        if df.obj < 0 {
            i += 1;
            continue;
        }
        let s = l.objs[df.obj].syms[df.sym];
        if df.weak {
            // the default: a definition in this object, another name, or null
            let tg = if s.tag >= 0 && s.tag < l.objs[df.obj].syms.len() { l.objs[df.obj].syms[s.tag] } else { Sym { name: "", value: 0, sec: SYM_ABSOLUTE, cls: CLASS_STATIC, tag: -1, secDef: false } };
            if tg.sec > 0 && tg.sec <= l.objs[df.obj].place.len() && l.objs[df.obj].place[tg.sec - 1] >= 0 {
                let pl = l.objs[df.obj].place[tg.sec - 1];
                addSym(ref l, ref p, s.name, pl, l.objs[df.obj].placeOff[tg.sec - 1] + tg.value, 0, false);
            } else {
                ref l.defIdx.put(s.name, -1);
                // another name: undefined here, or defined in a section left
                // out (a COMDAT another object's copy of was taken); an
                // absolute default (gcc's .weak.X.default) is null
                if (tg.sec == SYM_UNDEFINED || (tg.sec > 0 && tg.cls == CLASS_EXTERNAL)) && tg.name != "" && tg.name != s.name {
                    ref l.aliasIdx.put(s.name, l.aliasTo.len());
                    ref l.aliasTo.push(tg.name);
                } else {
                    ref l.nulls.put(s.name, 1);
                }
            }
            i += 1;
            continue;
        }
        if df.common {
            var align = 1;
            while align < s.value && align < 32 { align *= 2; }
            p.bssSize = (p.bssSize + align - 1) / align * align;
            p.bssAlign = maxi(p.bssAlign, align);
            addSym(ref l, ref p, s.name, elf.BSS, p.bssSize, s.value, false);
            p.bssSize += s.value;
        } else {
            let pl = l.objs[df.obj].place[s.sec - 1];
            if pl < 0 {
                // in a section left out: a reference to it is an import
                ref l.defIdx.put(s.name, -1);
                i += 1;
                continue;
            }
            addSym(ref l, ref p, s.name, pl, l.objs[df.obj].placeOff[s.sec - 1] + s.value, 0, false);
        }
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
            if l.objs[i].place[k] >= 0 && l.objs[i].secs[k].nrel > 0 {
                relocate(ref l, ref p, ref x, i, k, d, i);
                if l.err != "" { return l.err; }
            }
            k += 1;
        }
        i += 1;
    }
    if l.undef.len() > 0 {
        return "undefined C++ symbols, which no object, archive or import library defines (no system DLL exports them): {l.undef.join(", ")}";
    }

    // constructors: .CRT$XI* and .CRT$XC* in name order, then .ctors as
    // gcc's runtime runs them, from the last; TLS callbacks in name order
    sortCtors(ref l.ctors);
    var gnu = List<str>();
    for c in l.ctors {
        if c.sec.startsWith(".ctors") { ref gnu.push(c.sym); } else { ref x.ctors.push(c.sym); }
    }
    i = gnu.len() - 1;
    while i >= 0 {
        ref x.ctors.push(gnu[i]);
        i -= 1;
    }
    sortCtors(ref l.tlsCbs);
    for c in l.tlsCbs { ref x.tlsCallbacks.push(c.sym); }
    if x.tlsCallbacks.len() > 0 { x.hasTls = true; }
    if x.hasTls {
        x.tlsIndex = "_tls_index";
        if l.defIdx.get("_tls_index") < 0 {
            objlink.pad(ref p.data, 4);
            synthDef(ref l, ref p, "_tls_index", elf.DATA, p.data.len(), 4, false);
            pushBytes(ref p.data, [0, 0, 0, 0]);
        }
    }
    ""
}
