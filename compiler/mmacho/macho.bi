// macho: writes macOS executables (Mach-O, PIE) for x86-64 and Apple
// Silicon (arm64, macho_arm64.bi) from the same elf.Program that melf
// links for Linux (a port of compiler/macho/macho.go). dyld loads them
// directly: LC_MAIN names main,
// so there is no start stub. Imported functions and data are reached
// through __DATA_CONST,__got slots that dyld binds (classic LC_DYLD_INFO
// opcodes); absolute pointers in data are rebased by the ASLR slide. The
// image carries an ad-hoc code signature (codesign.bi), which Apple
// Silicon requires of every executable.
//
// Segments:
//
//	__PAGEZERO   4 GB of nothing at address 0
//	__TEXT       header and load commands, __text, __const (read-only data)
//	__DATA_CONST __got, __const (data read-only after fixups)
//	__DATA       __data, __bss
//	__LINKEDIT   rebase and bind opcodes, export trie, symbols, signature
//
// machobj.bi merges static C objects and archives into the Program first.

import util;
import std.crypto;
import melf.elf;
import mdbg.dbg;
import mdbg.dwarf;
import mmacho.codesign;
import mmacho.macho_arm64 as ma;

const BASE = 4294967296;
// x86-64 pages; arm64 ones are ma.ARM64_PAGE_SIZE
const PAGE_SIZE = 4096;

const MH_MAGIC64 = 4277009103;
const CPU_X86_64 = 16777223;
const CPU_SUB_ALL = 3;
const MH_EXECUTE = 2;
const MH_NOUNDEFS = 1;
const MH_DYLDLINK = 4;
const MH_TWOLEVEL = 128;
const MH_PIE = 2097152;
const LC_SEGMENT64 = 25;
const LC_SYMTAB = 2;
const LC_DYSYMTAB = 11;
const LC_LOAD_DYLIB = 12;
const LC_DYLINKER = 14;
const LC_UUID = 27;
const LC_CODE_SIG = 29;
const LC_BUILD_VER = 50;
const LC_DYLD_INFO = 2147483682;
const LC_MAIN = 2147483688;
const VM_READ = 1;
const VM_WRITE = 2;
const VM_EXEC = 4;
const SG_READONLY = 16;

const S_REGULAR = 0;
const S_ZEROFILL = 1;
const S_NONLAZY_PTR = 6;
const S_PURE_INSTR = 2147483648;
const S_SOME_INSTR = 1024;
const S_ATTR_DEBUG = 33554432;

const N_UNDF = 0;
const N_EXT = 1;
const N_SECT = 14;
const N_WEAK_REF = 64;

const INDIRECT_LOCAL = 2147483648;

const REBASE_TYPE_POINTER = 1;
const REBASE_SET_TYPE = 16;
const REBASE_SET_SEGOFF = 32;
const REBASE_DO_IMM_TIMES = 80;
const BIND_SET_DYLIB_IMM = 16;
const BIND_SET_DYLIB_SPEC = 48;
const BIND_SET_SYMBOL = 64;
const BIND_SET_TYPE = 80;
const BIND_SET_ADDEND = 96;
const BIND_SET_SEGOFF = 112;
const BIND_DO_BIND = 144;
const BIND_SYMBOL_FLAGS_WEAK_IMPORT = 1;
const BIND_TYPE_POINTER = 1;
const FLAT_LOOKUP = 14;
const FLAT_ORDINAL = 254;

const LIB_SYSTEM = "/usr/lib/libSystem.B.dylib";
const DYLINKER = "/usr/lib/dyld";

const MIN_OS = 659200;
const SDK = 917504;

const SEG_TEXT = 1;
const SEG_DATA_CONST = 2;
const SEG_DATA = 3;

fn alignUp(int x, int a) : int {
    if a <= 1 { return x; }
    (x + a - 1) & -a
}

fn maxi(int a, int b) : int { if a > b { a } else { b } }
fn pad8(int n) : int { alignUp(n, 8) }

fn hasExt(view str lib) : bool {
    // filepath.Ext: a dot in the last path element
    var i = lib.len() - 1;
    while i >= 0 {
        let c = lib.byteAt(i);
        if c == 47 { return false; }
        if c == 46 { return true; }
        i -= 1;
    }
    false
}

// dylibPath maps a library as the frontend names it to the dylib a macOS
// executable loads: libSystem for libc and libm, else the name itself (a
// path, or lib<name>.dylib for a bare name).
fn dylibPath(view str lib) : str {
    if lib == "" || lib == "c" || lib == "m" || lib == "libc.so.6" || lib == "libm.so.6" || lib == "libc" || lib == "libm" || lib == "libSystem" || lib == "System" { return LIB_SYSTEM; }
    if !hasExt(lib) && !(lib.len() > 0 && lib.byteAt(0) == 47) { return "lib{lib}.dylib"; }
    lib
}

fn strLess(view str a, view str b) : bool {
    var i = 0;
    while i < a.len() && i < b.len() {
        let x = a.byteAt(i);
        let y = b.byteAt(i);
        if x != y { return x < y; }
        i += 1;
    }
    a.len() < b.len()
}

// Buf is a little-endian byte writer.
struct Buf {
    List<u8> b;
}

impl Buf {
    fn u8(ref self, int x) { ref self.b.push(u8(x & 255)); }

    fn le(ref self, int x, int n) {
        var i = 0;
        while i < n {
            ref self.b.push(u8((x >> (8 * i)) & 255));
            i += 1;
        }
    }

    fn u32(ref self, int x) { ref self.le(x, 4); }
    fn u64(ref self, int x) { ref self.le(x, 8); }

    fn str(ref self, view str s) {
        var i = 0;
        while i < s.len() {
            ref self.b.push(s.byteAt(i));
            i += 1;
        }
    }

    fn zeros(ref self, int n) {
        var i = 0;
        while i < n {
            ref self.b.push(u8(0));
            i += 1;
        }
    }

    fn name16(ref self, view str s) {
        var i = 0;
        while i < 16 {
            if i < s.len() { ref self.b.push(s.byteAt(i)); } else { ref self.b.push(u8(0)); }
            i += 1;
        }
    }

    fn uleb(ref self, int x0) {
        var x = x0;
        while true {
            var c = x & 127;
            x = (x >> 7) & 144115188075855871;
            if x != 0 { c |= 128; }
            ref self.b.push(u8(c));
            if x == 0 { return; }
        }
    }

    fn sleb(ref self, int x0) {
        var x = x0;
        while true {
            var c = x & 127;
            x = x >> 7;
            let done = (x == 0 && (c & 64) == 0) || (x == -1 && (c & 64) != 0);
            if !done { c |= 128; }
            ref self.b.push(u8(c));
            if done { return; }
        }
    }
}

fn newBuf() : Buf { Buf { b: List<u8>() } }

fn put32(ref List<u8> b, int o, int v) {
    var i = 0;
    while i < 4 {
        b[o + i] = u8((v >> (8 * i)) & 255);
        i += 1;
    }
}

fn put64(ref List<u8> b, int o, int v) {
    put32(ref b, o, v);
    put32(ref b, o + 4, v >> 32);
}

fn copyIn(ref List<u8> dst, int at, view List<u8> src) {
    var i = 0;
    while i < src.len() {
        dst[at + i] = src[i];
        i += 1;
    }
}

// Section is a Mach-O section of a segment.
struct Section {
    str name;
    str seg;
    int addr;
    int size;
    int offset;
    int align;
    int flags;
}

struct Segment {
    str name;
    int vmaddr;
    int vmsize;
    int fileoff;
    int filesz;
    int maxprot;
    int initprot;
    int flags;
    List<Section> sects;
}

fn sect(str name, str seg, int addr, int size, int offset, int align, int flags) : Section {
    Section { name: name, seg: seg, addr: addr, size: size, offset: offset, align: align, flags: flags }
}

fn segment(str name, int vmaddr, int vmsize, int fileoff, int filesz, int maxprot, int initprot, int flags) : Segment {
    Segment { name: name, vmaddr: vmaddr, vmsize: vmsize, fileoff: fileoff, filesz: filesz, maxprot: maxprot, initprot: initprot, flags: flags, sects: List<Section>() }
}

// Layout holds the offsets symOff needs.
struct Layout {
    int textOff;
    int rodataOff;
    int relroOff;
    int dataOff;
    int bssOff;
}

fn secBase(view Layout l, int s) : int {
    if s == elf.TEXT { return l.textOff; }
    if s == elf.RODATA { return l.rodataOff; }
    if s == elf.RELRO { return l.relroOff; }
    if s == elf.DATA { return l.dataOff; }
    l.bssOff
}

fn symOffOf(view elf.Program p, view util.StrMap defs, view Layout l, view str n) : int {
    let d = defs.get(n);
    secBase(l, p.symSection[d]) + p.symOff[d]
}

// link produces the executable image (Go's Link). libIdx/libLibs give each
// imported symbol's library as the frontend names it; name is the
// signature's identifier (the output file's base name). Errors panic.
fn link(ref elf.Program p, view util.StrMap libIdx, view List<str> libLibs, view List<str> needed, str name0) : List<u8> {
    if p.entry == "" { panic("macho: no entry function"); }
    if p.arch != elf.AMD64 && p.arch != elf.ARM64 { panic("macho: unknown architecture {p.arch}"); }
    let a64 = p.arch == elf.ARM64;
    let page = if a64 { ma.ARM64_PAGE_SIZE } else { PAGE_SIZE };
    if a64 { ma.addBuiltins(ref p); }
    var defs = util.StrMap.new();
    var i = 0;
    while i < p.symName.len() {
        if defs.get(p.symName[i]) >= 0 { panic("macho: duplicate symbol {p.symName[i]}"); }
        ref defs.put(p.symName[i], i);
        i += 1;
    }
    let ent = defs.get(p.entry);
    if ent < 0 || p.symSection[ent] != elf.TEXT { panic("macho: entry {p.entry} is not a defined function"); }

    // GOT slots: imports first (bound by dyld), then defined symbols
    // (rebased).
    var gotSyms0 = List<str>();
    var seenGot = util.StrMap.new();
    var imports = List<str>();
    var isImport = util.StrMap.new();
    for r in p.textRelocs {
        if ma.isGOT(a64, r) {
            if seenGot.get(r.sym) < 0 {
                ref seenGot.put(r.sym, 1);
                ref gotSyms0.push(r.sym);
            }
            if defs.get(r.sym) < 0 && isImport.get(r.sym) < 0 {
                ref isImport.put(r.sym, 1);
                ref imports.push(r.sym);
            }
        } else if defs.get(r.sym) < 0 {
            panic("macho: direct reference to undefined symbol {r.sym} (imports must go through the GOT)");
        }
    }
    for s in p.drSym {
        if defs.get(s) < 0 && isImport.get(s) < 0 {
            ref isImport.put(s, 1);
            ref imports.push(s);
        }
    }
    // stable: undefined ones first
    var gotSyms = List<str>();
    for s in gotSyms0 {
        if defs.get(s) < 0 { ref gotSyms.push(s); }
    }
    for s in gotSyms0 {
        if defs.get(s) >= 0 { ref gotSyms.push(s); }
    }
    var gotIndex = util.StrMap.new();
    i = 0;
    while i < gotSyms.len() {
        ref gotIndex.put(gotSyms[i], i);
        i += 1;
    }

    // Libraries: libSystem, then any others.
    var dylibs = List<str>();
    ref dylibs.push(LIB_SYSTEM);
    var seenLib = util.StrMap.new();
    ref seenLib.put(LIB_SYSTEM, 1);
    for l in needed {
        let d = dylibPath(l);
        if seenLib.get(d) < 0 {
            ref seenLib.put(d, 1);
            ref dylibs.push(d);
        }
    }
    for s in imports {
        let li = libIdx.get(s);
        var lib = "";
        if li >= 0 { lib = libLibs[li]; }
        let d = dylibPath(lib);
        if seenLib.get(d) < 0 {
            ref seenLib.put(d, 1);
            ref dylibs.push(d);
        }
    }
    let flat = dylibs.len() > 1;

    // Load command sizes, to place __text after them.
    var sizeofcmds = 0;
    var ncmds = 0;
    sizeofcmds += 72;
    sizeofcmds += 72 + 160;
    sizeofcmds += 72 + 160;
    sizeofcmds += 72 + 160;
    ncmds += 4;
    var dw = dwarf.Sections { names: List<str>(), data: List<List<u8>>() };
    if p.hasDebug {
        dw = dwarf.DWARF(ref p.debug, 0);
        sizeofcmds += 72 + 80 * dw.names.len();
        ncmds += 1;
    }
    sizeofcmds += 72 + 48 + 24 + 80 + pad8(12 + DYLINKER.len() + 1) + 24 + 24 + 24;
    ncmds += 8;
    for d in dylibs {
        sizeofcmds += pad8(24 + d.len() + 1);
        ncmds += 1;
    }
    sizeofcmds += 16;
    ncmds += 1;
    let headerSize = 32 + sizeofcmds;

    // __TEXT
    var L = Layout { textOff: 0, rodataOff: 0, relroOff: 0, dataOff: 0, bssOff: 0 };
    // code from C objects may need more than 16-byte alignment
    let textAlign = maxi(16, p.textAlign);
    L.textOff = alignUp(headerSize, textAlign);
    L.rodataOff = alignUp(L.textOff + p.text.len(), maxi(p.rodataAlign, 1));
    let textSegSize = alignUp(L.rodataOff + p.rodata.len(), page);
    // __DATA_CONST
    let dcOff = textSegSize;
    let gotOff = dcOff;
    L.relroOff = alignUp(gotOff + 8 * gotSyms.len(), maxi(p.relroAlign, 1));
    let dcSize = maxi(alignUp(L.relroOff + p.relro.len() - dcOff, page), page);
    // __DATA
    let dOff = dcOff + dcSize;
    L.dataOff = alignUp(dOff, maxi(p.dataAlign, 1));
    let dataFileEnd = L.dataOff + p.data.len();
    L.bssOff = alignUp(dataFileEnd, maxi(p.bssAlign, 1));
    let dFileSize = alignUp(dataFileEnd - dOff, page);
    let dVMSize = maxi(alignUp(L.bssOff + p.bssSize - dOff, page), page);
    var linkOff = dOff + dFileSize;
    let dwarfOff = linkOff;
    var dwarfSize = 0;
    if p.hasDebug {
        dw = dwarf.DWARF(ref p.debug, BASE + L.textOff);
        for d in dw.data { dwarfSize += d.len(); }
        dwarfSize = alignUp(dwarfSize, page);
        linkOff += dwarfSize;
    }

    // Code relocations (addresses from BASE, which ADRP's pages need).
    var text = p.text;
    for r in p.textRelocs {
        let P = BASE + L.textOff + r.off;
        var S = BASE;
        if ma.isGOT(a64, r) { S += gotOff + 8 * gotIndex.get(r.sym); } else { S += symOffOf(p, defs, L, r.sym); }
        ma.patch(a64, ref text, r, P, S);
    }

    // The file, up to __LINKEDIT.
    var out = codesign.zeros(linkOff);
    copyIn(ref out, L.textOff, text);
    copyIn(ref out, L.rodataOff, p.rodata);
    copyIn(ref out, L.relroOff, p.relro);
    copyIn(ref out, L.dataOff, p.data);
    // PC-relative data relocations (from C objects): S + A - P
    i = 0;
    while i < p.xrSym.len() {
        let sec = p.xrSection[i];
        let size = if sec == elf.RODATA { p.rodata.len() } else if sec == elf.RELRO { p.relro.len() } else if sec == elf.DATA { p.data.len() } else { 0 };
        let n = if p.xrKind[i] == elf.XR_PC64 { 8 } else { 4 };
        if p.xrOff[i] < 0 || p.xrOff[i] + n > size { panic("macho: PC-relative data relocation at {p.xrOff[i]} in {elf.sectionName(sec)} out of bounds"); }
        if defs.get(p.xrSym[i]) < 0 { panic("macho: PC-relative data relocation to undefined symbol {p.xrSym[i]}"); }
        let where = secBase(L, sec) + p.xrOff[i];
        let v = symOffOf(p, defs, L, p.xrSym[i]) + p.xrAddend[i] - where;
        if n == 4 {
            if v < -2147483648 || v >= 2147483648 { panic("macho: PC-relative data relocation to {p.xrSym[i]} out of range"); }
            put32(ref out, where, v);
        } else {
            put64(ref out, where, v);
        }
        i += 1;
    }
    var dwarfSects = List<Section>();
    var at = dwarfOff;
    i = 0;
    while i < dw.names.len() {
        copyIn(ref out, at, dw.data[i]);
        let nm = dw.names[i];
        ref dwarfSects.push(sect("__{nm.sub(1, nm.len())}", "__DWARF", BASE + dOff + dVMSize + at - dwarfOff, dw.data[i].len(), at, 1, S_ATTR_DEBUG));
        at += dw.data[i].len();
        i += 1;
    }

    // Rebase and bind opcodes.
    var rbSeg = List<int>();
    var rbOff = List<int>();
    var bdSeg = List<int>();
    var bdOff = List<int>();
    var bdSym = List<str>();
    var bdAdd = List<int>();
    i = 0;
    while i < gotSyms.len() {
        let s = gotSyms[i];
        let a = gotOff + 8 * i;
        if defs.get(s) >= 0 {
            put64(ref out, a, BASE + symOffOf(p, defs, L, s));
            ref rbSeg.push(SEG_DATA_CONST);
            ref rbOff.push(a - dcOff);
        } else {
            ref bdSeg.push(SEG_DATA_CONST);
            ref bdOff.push(a - dcOff);
            ref bdSym.push(s);
            ref bdAdd.push(0);
        }
        i += 1;
    }
    i = 0;
    while i < p.drSym.len() {
        var a = 0;
        var seg = SEG_DATA;
        let sec = p.drSection[i];
        if sec == elf.RELRO {
            a = L.relroOff + p.drOff[i];
            seg = SEG_DATA_CONST;
        } else if sec == elf.DATA {
            a = L.dataOff + p.drOff[i];
        } else {
            panic("macho: data relocation in section {elf.sectionName(sec)}");
        }
        let segStart = if seg == SEG_DATA_CONST { dcOff } else { dOff };
        if defs.get(p.drSym[i]) >= 0 {
            put64(ref out, a, BASE + symOffOf(p, defs, L, p.drSym[i]) + p.drAddend[i]);
            ref rbSeg.push(seg);
            ref rbOff.push(a - segStart);
        } else {
            ref bdSeg.push(seg);
            ref bdOff.push(a - segStart);
            ref bdSym.push(p.drSym[i]);
            ref bdAdd.push(p.drAddend[i]);
        }
        i += 1;
    }
    var rebase = newBuf();
    if rbSeg.len() > 0 {
        ref rebase.u8(REBASE_SET_TYPE | REBASE_TYPE_POINTER);
        i = 0;
        while i < rbSeg.len() {
            ref rebase.u8(REBASE_SET_SEGOFF | rbSeg[i]);
            ref rebase.uleb(rbOff[i]);
            ref rebase.u8(REBASE_DO_IMM_TIMES | 1);
            i += 1;
        }
    }
    ref rebase.u8(0);
    var bind = newBuf();
    i = 0;
    while i < bdSeg.len() {
        if flat { ref bind.u8(BIND_SET_DYLIB_SPEC | FLAT_LOOKUP); } else { ref bind.u8(BIND_SET_DYLIB_IMM | 1); }
        // a weak import (C's weak reference) is null when missing
        if p.weakImports.get(bdSym[i]) >= 0 { ref bind.u8(BIND_SET_SYMBOL | BIND_SYMBOL_FLAGS_WEAK_IMPORT); } else { ref bind.u8(BIND_SET_SYMBOL); }
        ref bind.str("_{ma.dyldName(a64, bdSym[i])}");
        ref bind.u8(0);
        ref bind.u8(BIND_SET_TYPE | BIND_TYPE_POINTER);
        if bdAdd[i] != 0 {
            ref bind.u8(BIND_SET_ADDEND);
            ref bind.sleb(bdAdd[i]);
        }
        ref bind.u8(BIND_SET_SEGOFF | bdSeg[i]);
        ref bind.uleb(bdOff[i]);
        ref bind.u8(BIND_DO_BIND);
        i += 1;
    }
    ref bind.u8(0);
    // export trie: __mh_execute_header at offset 0
    var export = newBuf();
    ref export.u8(0);
    ref export.u8(1);
    ref export.str("__mh_execute_header");
    ref export.u8(0);
    ref export.uleb(export.b.len() + 1);
    for x in [2, 0, 0, 0] { ref export.u8(x); }

    // Symbols: locals (defined), then undefined imports.
    var strtab = newBuf();
    ref strtab.u8(32);
    ref strtab.u8(0);
    var nStrx = List<int>();
    var nTyp = List<int>();
    var nSect = List<int>();
    var nDesc = List<int>();
    var nValue = List<int>();
    // locals by address (stable)
    var order = List<int>();
    i = 0;
    while i < p.symName.len() {
        let so = symOffOf(p, defs, L, p.symName[i]);
        var j = order.len();
        ref order.push(i);
        while j > 0 && symOffOf(p, defs, L, p.symName[order[j - 1]]) > so {
            order[j] = order[j - 1];
            j -= 1;
        }
        order[j] = i;
        i += 1;
    }
    for k in order {
        ref nStrx.push(strtab.b.len());
        ref strtab.str("_{p.symName[k]}");
        ref strtab.u8(0);
        ref nTyp.push(N_SECT);
        ref nSect.push(sectNum(p.symSection[k]));
        ref nDesc.push(0);
        ref nValue.push(BASE + symOffOf(p, defs, L, p.symName[k]));
    }
    let nlocal = nStrx.len();
    var undefIdx = util.StrMap.new();
    var sortedImports = imports;
    i = 1;
    while i < sortedImports.len() {
        let x = sortedImports[i];
        var j = i;
        while j > 0 && strLess(x, sortedImports[j - 1]) {
            sortedImports[j] = sortedImports[j - 1];
            j -= 1;
        }
        sortedImports[j] = x;
        i += 1;
    }
    for s in sortedImports {
        ref undefIdx.put(s, nStrx.len());
        ref nStrx.push(strtab.b.len());
        ref strtab.str("_{ma.dyldName(a64, s)}");
        ref strtab.u8(0);
        var ord = 1;
        if flat { ord = FLAT_ORDINAL; }
        ref nTyp.push(N_UNDF | N_EXT);
        ref nSect.push(0);
        ref nDesc.push((ord << 8) | (if p.weakImports.get(s) >= 0 { N_WEAK_REF } else { 0 }));
        ref nValue.push(0);
    }
    while strtab.b.len() % 8 != 0 { ref strtab.u8(0); }
    var indirect = List<int>();
    for s in gotSyms {
        let k = undefIdx.get(s);
        if k >= 0 { ref indirect.push(k); } else { ref indirect.push(INDIRECT_LOCAL); }
    }

    // __LINKEDIT layout.
    var le = newBuf();
    let rebaseOff = linkOff + le.b.len();
    for x in rebase.b { ref le.b.push(x); }
    while le.b.len() % 8 != 0 { ref le.u8(0); }
    let bindOff = linkOff + le.b.len();
    for x in bind.b { ref le.b.push(x); }
    while le.b.len() % 8 != 0 { ref le.u8(0); }
    let exportOff = linkOff + le.b.len();
    for x in export.b { ref le.b.push(x); }
    while le.b.len() % 8 != 0 { ref le.u8(0); }
    let symOffset = linkOff + le.b.len();
    i = 0;
    while i < nStrx.len() {
        ref le.u32(nStrx[i]);
        ref le.u8(nTyp[i]);
        ref le.u8(nSect[i]);
        ref le.le(nDesc[i], 2);
        ref le.u64(nValue[i]);
        i += 1;
    }
    let indirectOff = linkOff + le.b.len();
    for x in indirect { ref le.u32(x); }
    let strOff = linkOff + le.b.len();
    for x in strtab.b { ref le.b.push(x); }
    while le.b.len() % 16 != 0 { ref le.u8(0); }
    let sigOff = linkOff + le.b.len();
    var name = name0;
    if name == "" { name = "a.out"; }
    let sigSize = codesign.signatureSize(sigOff, name);
    let linkSize = sigOff + sigSize - linkOff;

    var segs = List<Segment>();
    ref segs.push(segment("__PAGEZERO", 0, BASE, 0, 0, 0, 0, 0));
    var ts = segment("__TEXT", BASE, textSegSize, 0, textSegSize, VM_READ | VM_EXEC, VM_READ | VM_EXEC, 0);
    ref ts.sects.push(sect("__text", "__TEXT", BASE + L.textOff, p.text.len(), L.textOff, textAlign, S_REGULAR | S_PURE_INSTR | S_SOME_INSTR));
    ref ts.sects.push(sect("__const", "__TEXT", BASE + L.rodataOff, p.rodata.len(), L.rodataOff, maxi(p.rodataAlign, 1), 0));
    ref segs.push(ts);
    var dc = segment("__DATA_CONST", BASE + dcOff, dcSize, dcOff, dcSize, VM_READ | VM_WRITE, VM_READ | VM_WRITE, SG_READONLY);
    ref dc.sects.push(sect("__got", "__DATA_CONST", BASE + gotOff, 8 * gotSyms.len(), gotOff, 8, S_NONLAZY_PTR));
    ref dc.sects.push(sect("__const", "__DATA_CONST", BASE + L.relroOff, p.relro.len(), L.relroOff, maxi(p.relroAlign, 1), 0));
    ref segs.push(dc);
    var ds = segment("__DATA", BASE + dOff, dVMSize, dOff, dFileSize, VM_READ | VM_WRITE, VM_READ | VM_WRITE, 0);
    ref ds.sects.push(sect("__data", "__DATA", BASE + L.dataOff, p.data.len(), L.dataOff, maxi(p.dataAlign, 1), 0));
    ref ds.sects.push(sect("__bss", "__DATA", BASE + L.bssOff, p.bssSize, 0, maxi(p.bssAlign, 1), S_ZEROFILL));
    ref segs.push(ds);
    if dwarfSects.len() > 0 {
        var dws = segment("__DWARF", BASE + dOff + dVMSize, dwarfSize, dwarfOff, dwarfSize, 0, 0, 0);
        dws.sects = dwarfSects;
        ref segs.push(dws);
    }
    ref segs.push(segment("__LINKEDIT", BASE + dOff + dVMSize + dwarfSize, alignUp(linkSize, page), linkOff, linkSize, VM_READ, VM_READ, 0));

    // Header and load commands.
    var h = newBuf();
    let flags = MH_NOUNDEFS | MH_DYLDLINK | MH_TWOLEVEL | MH_PIE;
    let cpu = if a64 { ma.CPU_ARM64 } else { CPU_X86_64 };
    let sub = if a64 { ma.CPU_SUB_ARM64_ALL } else { CPU_SUB_ALL };
    for x in [MH_MAGIC64, cpu, sub, MH_EXECUTE, ncmds, sizeofcmds, flags, 0] { ref h.u32(x); }
    for s in segs {
        ref h.u32(LC_SEGMENT64);
        ref h.u32(72 + 80 * s.sects.len());
        ref h.name16(s.name);
        ref h.u64(s.vmaddr);
        ref h.u64(s.vmsize);
        ref h.u64(s.fileoff);
        ref h.u64(s.filesz);
        ref h.u32(s.maxprot);
        ref h.u32(s.initprot);
        ref h.u32(s.sects.len());
        ref h.u32(s.flags);
        for x in s.sects {
            ref h.name16(x.name);
            ref h.name16(x.seg);
            ref h.u64(x.addr);
            ref h.u64(x.size);
            var al = 0;
            while (1 << al) < x.align { al += 1; }
            ref h.u32(x.offset);
            ref h.u32(al);
            ref h.u32(0);
            ref h.u32(0);
            ref h.u32(x.flags);
            ref h.u32(0);
            ref h.u32(0);
            ref h.u32(0);
        }
    }
    for x in [LC_DYLD_INFO, 48, rebaseOff, rebase.b.len(), bindOff, bind.b.len(), 0, 0, 0, 0, exportOff, export.b.len()] { ref h.u32(x); }
    for x in [LC_SYMTAB, 24, symOffset, nStrx.len(), strOff, strtab.b.len()] { ref h.u32(x); }
    for x in [LC_DYSYMTAB, 80, 0, nlocal, nlocal, 0, nlocal, nStrx.len() - nlocal, 0, 0, 0, 0, 0, 0, indirectOff, indirect.len(), 0, 0, 0, 0] { ref h.u32(x); }
    let dl = pad8(12 + DYLINKER.len() + 1);
    ref h.u32(LC_DYLINKER);
    ref h.u32(dl);
    ref h.u32(12);
    ref h.str(DYLINKER);
    ref h.zeros(dl - 12 - DYLINKER.len());
    let uuidAt = h.b.len() + 8;
    ref h.u32(LC_UUID);
    ref h.u32(24);
    ref h.zeros(16);
    let minOS = if a64 { ma.ARM64_MIN_OS } else { MIN_OS };
    for x in [LC_BUILD_VER, 24, 1, minOS, SDK, 0] { ref h.u32(x); }
    ref h.u32(LC_MAIN);
    ref h.u32(24);
    ref h.u64(symOffOf(p, defs, L, p.entry));
    ref h.u64(0);
    for d in dylibs {
        let n = pad8(24 + d.len() + 1);
        for x in [LC_LOAD_DYLIB, n, 24, 2, 65536, 65536] { ref h.u32(x); }
        ref h.str(d);
        ref h.zeros(n - 24 - d.len());
    }
    for x in [LC_CODE_SIG, 16, sigOff, sigSize] { ref h.u32(x); }
    if h.b.len() != headerSize { panic("macho: header is {h.b.len()} bytes, expected {headerSize}"); }
    copyIn(ref out, 0, h.b);

    var img = out;
    for x in le.b { ref img.push(x); }
    // UUID: a hash of the image so far (deterministic builds)
    let sum = crypto.sha256(img);
    i = 0;
    while i < 16 {
        img[uuidAt + i] = sum[i];
        i += 1;
    }
    img[uuidAt + 6] = u8((int(img[uuidAt + 6]) & 15) | 48);
    img[uuidAt + 8] = u8((int(img[uuidAt + 8]) & 63) | 128);
    let sig = codesign.sign(img, name, textSegSize);
    if sig.len() != sigSize { panic("macho: signature is {sig.len()} bytes, expected {sigSize}"); }
    for x in sig { ref img.push(x); }
    img
}

fn sectNum(int s) : int {
    if s == elf.TEXT { return 1; }
    if s == elf.RODATA { return 2; }
    if s == elf.RELRO { return 4; }
    if s == elf.DATA { return 5; }
    6
}
