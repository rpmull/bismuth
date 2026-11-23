// elf: writes dynamically linked x86-64 ELF executables (PIE) that the
// system dynamic loader runs directly (a port of compiler/elf/elf.go). It
// is a tiny static linker: it lays out code and data, resolves code
// relocations, builds the GOT, the dynamic symbol table, hash table and
// dynamic relocations, and supplies the process entry stub (_start) that
// calls __libc_start_main.
//
// The output is ET_DYN (position independent executable) with:
//
//	R  segment: headers, .interp, .dynsym, .dynstr, .hash, .rela.dyn, .rodata
//	RX segment: .text (starting with _start)
//	RW segment: .dynamic, .got, .data.rel.ro (RELRO) | .data, .bss
//
// objlink.bi merges static C objects and archives into a Program first.

import util;
import mx86.x86;
import mx86.asm;
import mx86.insts;
import mdbg.dbg;
import mdbg.dwarf;
import melf.elf_arm64;

const AMD64 = 0;
const ARM64 = 1;

// sections
const TEXT = 0;
const RODATA = 1;
const RELRO = 2;
const DATA = 3;
const BSS = 4;

// PC-relative data relocation kinds (Program.xr*): write the 32- or
// 64-bit S + A - P.
const XR_PC32 = 0;
const XR_PC64 = 1;

fn sectionName(int s) : str {
    let names = ["text", "rodata", "relro", "data", "bss"];
    names[s]
}

// Program is the input to link. Symbols and data relocations are parallel
// lists.
struct Program {
    int arch;
    List<u8> text;
    List<x86.Reloc> textRelocs;

    List<u8> rodata;
    int rodataAlign;
    List<u8> relro;
    int relroAlign;
    List<u8> data;
    int dataAlign;
    int bssSize;
    int bssAlign;

    List<int> drSection;
    List<int> drOff;
    List<str> drSym;
    List<int> drAddend;

    List<str> symName;
    List<int> symSection;
    List<int> symOff;
    List<int> symSize;
    List<bool> symFunc;
    List<bool> symExport;

    // xr* are PC-relative relocations in data (a C switch table's
    // entries), to defined symbols only; parallel lists
    List<int> xrSection;
    List<int> xrOff;
    List<int> xrKind;
    List<str> xrSym;
    List<int> xrAddend;

    // textAlign, when over 16, is the alignment code in text needs (from a
    // linked C object)
    int textAlign;

    // importData names imported symbols that are data objects, and
    // weakImports those a missing definition of leaves null
    util.StrMap importData;
    util.StrMap weakImports;

    List<str> needed;
    List<str> runPath;

    str entry;
    str interp;

    // library: a shared object (bic build --library) rather than a program:
    // no interpreter and no _start; entry is the library's init function,
    // run from DT_INIT_ARRAY, and fini (if any) its exit function, run from
    // DT_FINI_ARRAY
    bool library = false;
    str fini = "";

    // debug, when hasDebug, describes the program for debuggers: link adds
    // DWARF sections (not loaded at run time). Code offsets in it are
    // relative to text.
    bool hasDebug;
    dbg.Info debug;
}

fn newProgram() : Program {
    Program {
        arch: AMD64, text: List<u8>(), textRelocs: List<x86.Reloc>(), rodata: List<u8>(), rodataAlign: 0, relro: List<u8>(), relroAlign: 0,
        data: List<u8>(), dataAlign: 0, bssSize: 0, bssAlign: 0, drSection: List<int>(), drOff: List<int>(), drSym: List<str>(), drAddend: List<int>(),
        symName: List<str>(), symSection: List<int>(), symOff: List<int>(), symSize: List<int>(), symFunc: List<bool>(), symExport: List<bool>(),
        xrSection: List<int>(), xrOff: List<int>(), xrKind: List<int>(), xrSym: List<str>(), xrAddend: List<int>(), textAlign: 0,
        importData: util.StrMap.new(), weakImports: util.StrMap.new(), needed: List<str>(), runPath: List<str>(), entry: "", interp: "",
        hasDebug: false, debug: dbg.newInfo(),
    }
}

impl Program {
    fn addSymbol(ref self, str name, int section, int off, int size, bool func, bool export) {
        ref self.symName.push(name);
        ref self.symSection.push(section);
        ref self.symOff.push(off);
        ref self.symSize.push(size);
        ref self.symFunc.push(func);
        ref self.symExport.push(export);
    }

    fn addDataReloc(ref self, int section, int off, str sym, int addend) {
        ref self.drSection.push(section);
        ref self.drOff.push(off);
        ref self.drSym.push(sym);
        ref self.drAddend.push(addend);
    }

    fn addXReloc(ref self, int section, int off, int kind, str sym, int addend) {
        ref self.xrSection.push(section);
        ref self.xrOff.push(off);
        ref self.xrKind.push(kind);
        ref self.xrSym.push(sym);
        ref self.xrAddend.push(addend);
    }
}

const PAGE_SIZE = 4096;
const PT_NULL = 0;
const PT_LOAD = 1;
const PT_DYNAMIC = 2;
const PT_INTERP = 3;
const PT_PHDR = 6;
const PT_GNU_STACK = 1685382481;
const PT_GNU_RELRO = 1685382482;
const PF_X = 1;
const PF_W = 2;
const PF_R = 4;
const DT_NULL = 0;
const DT_NEEDED = 1;
const DT_HASH = 4;
const DT_STRTAB = 5;
const DT_SYMTAB = 6;
const DT_RELA = 7;
const DT_RELASZ = 8;
const DT_RELAENT = 9;
const DT_STRSZ = 10;
const DT_SYMENT = 11;
const DT_DEBUG = 21;
const DT_FLAGS = 30;
const DT_RUNPATH = 29;
const DT_FLAGS_1 = 1879048187;
const DT_INIT_ARRAY = 25;
const DT_FINI_ARRAY = 26;
const DT_INIT_ARRAYSZ = 27;
const DT_FINI_ARRAYSZ = 28;
const DT_RELACOUNT = 1879048185;
const DF_BIND_NOW = 8;
const DF_1_NOW = 1;
const DF_1_PIE = 134217728;
const R_X86_64_64 = 1;
const R_X86_64_GLOB_DAT = 6;
const R_X86_64_RELATIVE = 8;
const STB_LOCAL = 0;
const STB_GLOBAL = 1;
const STB_WEAK = 2;
const STT_OBJECT = 1;
const STT_FUNC = 2;
const SHT_PROGBITS = 1;
const SHT_SYMTAB = 2;
const SHT_STRTAB = 3;
const SHT_RELA = 4;
const SHT_HASH = 5;
const SHT_DYNAMIC = 6;
const SHT_NOBITS = 8;
const SHT_DYNSYM = 11;
const SHF_WRITE = 1;
const SHF_ALLOC = 2;
const SHF_EXECINSTR = 4;
const EHDR_SIZE = 64;
const PHDR_SIZE = 56;
const SHDR_SIZE = 64;
const SYM_SIZE = 24;
const RELA_SIZE = 24;
const DYN_SIZE = 16;
const DEFAULT_INTERP = "/lib64/ld-linux-x86-64.so.2";
const LIBC_START_MAIN = "__libc_start_main";
const START_SYMBOL = "_start";
const TEXT_ALIGNMENT = 16;
const DEFAULT_SONAME = "libc.so.6";
const NUM_PROG_HEADERS = 9;
const SECTION_COUNT = 16;
const EHDR_MACHINE_X64 = 62;
const EHDR_TYPE_DYN = 3;

// Strtab is a string table with deduplication.
struct Strtab {
    List<u8> buf;
    util.StrMap idx;
}

fn newStrtab() : Strtab {
    var s = Strtab { buf: List<u8>(), idx: util.StrMap.new() };
    ref s.buf.push(u8(0));
    ref s.idx.put("", 0);
    s
}

impl Strtab {
    fn add(ref self, str x) : int {
        let have = self.idx.get(x);
        if have >= 0 { return have; }
        let i = self.buf.len();
        var k = 0;
        while k < x.len() {
            ref self.buf.push(x.byteAt(k));
            k += 1;
        }
        ref self.buf.push(u8(0));
        ref self.idx.put(x, i);
        i
    }
}

fn alignUp(int x, int a) : int {
    if a <= 1 { return x; }
    (x + a - 1) & -a
}

fn elfHash(view str name) : int {
    var h = 0;
    var i = 0;
    while i < name.len() {
        h = ((h << 4) + int(name.byteAt(i))) & 4294967295;
        let g = h & 4026531840;
        if g != 0 { h = h ^ (g >> 24); }
        h = h & ~g;
        i += 1;
    }
    h
}

// startStub assembles _start. It calls
// __libc_start_main(main, argc, argv, 0, 0, rtld_fini, stack_end).
fn startStub(str entry) : asm.Asm {
    var a = asm.newAsm();
    ref a.alu(insts.XOR, 4, x86.R(x86.RBP), x86.R(x86.RBP));
    ref a.mov(8, x86.R(x86.R9), x86.R(x86.RDX));
    ref a.pop(x86.RSI);
    ref a.mov(8, x86.R(x86.RDX), x86.R(x86.RSP));
    ref a.alu(insts.AND, 8, x86.R(x86.RSP), x86.Imm(-16));
    ref a.push(x86.RAX);
    ref a.push(x86.RSP);
    ref a.alu(insts.XOR, 4, x86.R(x86.R8), x86.R(x86.R8));
    ref a.alu(insts.XOR, 4, x86.R(x86.RCX), x86.R(x86.RCX));
    ref a.lea(8, x86.RDI, x86.ripSym(entry, 0));
    ref a.callInd(x86.M(x86.gotSym(LIBC_START_MAIN)));
    ref a.hlt();
    ref a.align(TEXT_ALIGNMENT);
    ref a.finish();
    a
}

fn put16(ref List<u8> b, int o, int v) {
    b[o] = u8(v & 255);
    b[o + 1] = u8((v >> 8) & 255);
}

fn put32(ref List<u8> b, int o, int v) {
    var i = 0;
    while i < 4 {
        b[o + i] = u8((v >> (8 * i)) & 255);
        i += 1;
    }
}

fn put64(ref List<u8> b, int o, int v) {
    var i = 0;
    while i < 8 {
        b[o + i] = u8((v >> (8 * i)) & 255);
        i += 1;
    }
}

fn copyAt(ref List<u8> img, int o, view List<u8> src) {
    var i = 0;
    while i < src.len() {
        img[o + i] = src[i];
        i += 1;
    }
}

fn appendBytes(ref List<u8> img, view List<u8> src) {
    for b in src { ref img.push(b); }
}

fn appendZeros(ref List<u8> img, int n) {
    var i = 0;
    while i < n {
        ref img.push(u8(0));
        i += 1;
    }
}

fn maxi(int a, int b) : int { if a > b { a } else { b } }

// Layout holds the addresses of the image's parts. Each PT_LOAD segment
// sits in the file at its address less its delta (0 for the first), so the
// file holds no page padding between segments: an offset only has to match
// its address modulo the page size.
struct Layout {
    int interpOff;
    int dynsymOff;
    int dynstrOff;
    int hashOff;
    int relaOff;
    int rodataOff;
    int textOff;
    int dynamicOff;
    int gotOff;
    int relroOff;
    int dataOff;
    int bssOff;
    int rEnd;
    int rxEnd;
    int relroEnd;
    int rwFileEnd;
    int rwMemEnd;
    int dRX;
    int dRW;
    int dData;
}

// fileOff is where address a of the image is in the file.
fn fileOff(view Layout l, int a) : int {
    if a < l.textOff { return a; }
    if a < l.dynamicOff { return a - l.dRX; }
    if a < l.dataOff { return a - l.dRW; }
    a - l.dData
}

fn secBase(view Layout l, int s) : int {
    if s == TEXT { return l.textOff; }
    if s == RODATA { return l.rodataOff; }
    if s == RELRO { return l.relroOff; }
    if s == DATA { return l.dataOff; }
    l.bssOff
}

// section header indexes
const SH_INTERP = 1;
const SH_DYNSYM = 2;
const SH_DYNSTR = 3;
const SH_HASH = 4;
const SH_RELA = 5;
const SH_RODATA = 6;
const SH_TEXT = 7;
const SH_DYNAMIC = 8;
const SH_GOT = 9;
const SH_RELRO = 10;
const SH_DATA = 11;
const SH_BSS = 12;
const SH_SYMTAB = 13;
const SH_STRTAB = 14;
const SH_SHSTRTAB = 15;

fn secIndex(int s) : int {
    if s == TEXT { return SH_TEXT; }
    if s == RODATA { return SH_RODATA; }
    if s == RELRO { return SH_RELRO; }
    if s == DATA { return SH_DATA; }
    SH_BSS
}

// Shdrs are section headers as parallel lists.
struct Shdrs {
    List<str> name;
    List<int> typ;
    List<int> flags;
    List<int> addr;
    List<int> off;
    List<int> size;
    List<int> link;
    List<int> info;
    List<int> align;
    List<int> entsize;
}

impl Shdrs {
    fn add(ref self, str name, int typ, int flags, int addr, int off, int size, int link, int info, int align, int entsize) {
        ref self.name.push(name);
        ref self.typ.push(typ);
        ref self.flags.push(flags);
        ref self.addr.push(addr);
        ref self.off.push(off);
        ref self.size.push(size);
        ref self.link.push(link);
        ref self.info.push(info);
        ref self.align.push(align);
        ref self.entsize.push(entsize);
    }
}

fn writeSym(ref List<u8> symtab, ref Strtab strt, view Program p, view Layout l, view util.StrMap defs, int i, int bind) {
    var e = List<u8>();
    appendZeros(ref e, SYM_SIZE);
    put32(ref e, 0, ref strt.add(p.symName[i]));
    var typ = STT_OBJECT;
    if p.symFunc[i] { typ = STT_FUNC; }
    e[4] = u8((bind << 4) | typ);
    put16(ref e, 6, secIndex(p.symSection[i]));
    let d = defs.get(p.symName[i]);
    put64(ref e, 8, secBase(l, p.symSection[d]) + p.symOff[d]);
    put64(ref e, 16, p.symSize[i]);
    appendBytes(ref symtab, e);
}

// link produces the executable image (Go's Link); errors panic.
fn link(ref Program p0) : List<u8> {
    if p0.entry == "" { panic("elf: no entry function"); }
    if p0.arch != AMD64 && p0.arch != ARM64 { panic("elf: unknown architecture {p0.arch}"); }
    // a library's init and fini functions are called through pointers in
    // RELRO (DT_INIT_ARRAY, DT_FINI_ARRAY), relocated to their addresses
    var initSlot = -1;
    var finiSlot = -1;
    if p0.library {
        if p0.relroAlign < 8 { p0.relroAlign = 8; }
        while p0.relro.len() % 8 != 0 { ref p0.relro.push(u8(0)); }
        initSlot = p0.relro.len();
        appendZeros(ref p0.relro, 8);
        ref p0.drSection.push(RELRO);
        ref p0.drOff.push(initSlot);
        ref p0.drSym.push(p0.entry);
        ref p0.drAddend.push(0);
        if p0.fini != "" {
            finiSlot = p0.relro.len();
            appendZeros(ref p0.relro, 8);
            ref p0.drSection.push(RELRO);
            ref p0.drOff.push(finiSlot);
            ref p0.drSym.push(p0.fini);
            ref p0.drAddend.push(0);
        }
    }
    // an AArch64 program's code relocations are x86.Reloc values holding
    // arm64 relocation kinds (see elf_arm64.bi)
    let a64 = p0.arch == ARM64;
    var interp = p0.interp;
    var pageSize = PAGE_SIZE;
    var machine = EHDR_MACHINE_X64;
    var relDynAbs = R_X86_64_64;
    var relDynGlob = R_X86_64_GLOB_DAT;
    var relDynRel = R_X86_64_RELATIVE;
    var stub = List<u8>();
    var relocs = List<x86.Reloc>();
    if p0.library {
        // no interpreter, no process entry
        interp = "";
        if a64 {
            pageSize = elf_arm64.ARM64_PAGE_SIZE;
            machine = elf_arm64.EHDR_MACHINE_A64;
            relDynAbs = elf_arm64.R_AARCH64_ABS64;
            relDynGlob = elf_arm64.R_AARCH64_GLOB_DAT;
            relDynRel = elf_arm64.R_AARCH64_RELATIVE;
        }
    } else if a64 {
        if interp == "" { interp = elf_arm64.ARM64_INTERP; }
        pageSize = elf_arm64.ARM64_PAGE_SIZE;
        machine = elf_arm64.EHDR_MACHINE_A64;
        relDynAbs = elf_arm64.R_AARCH64_ABS64;
        relDynGlob = elf_arm64.R_AARCH64_GLOB_DAT;
        relDynRel = elf_arm64.R_AARCH64_RELATIVE;
        let sa = elf_arm64.startStubARM64(p0.entry);
        if sa.err != "" { panic(sa.err); }
        stub = sa.buf;
        for r in sa.relocs { ref relocs.push(elf_arm64.toX86(r)); }
    } else {
        if interp == "" { interp = DEFAULT_INTERP; }
        let sa = startStub(p0.entry);
        if sa.err != "" { panic(sa.err); }
        stub = sa.buf;
        for r in sa.relocs { ref relocs.push(r); }
    }
    // code from C objects may need more than 16-byte alignment
    if p0.textAlign > TEXT_ALIGNMENT {
        while stub.len() % p0.textAlign != 0 { ref stub.push(u8(0)); }
    }
    for r0 in p0.textRelocs {
        var r = r0;
        r.off += stub.len();
        ref relocs.push(r);
    }
    let stubLen = stub.len();
    var text = List<u8>.withCapacity(stubLen + p0.text.len());
    appendBytes(ref text, stub);
    appendBytes(ref text, p0.text);

    // Defined symbols: _start, then the program's.
    var p = newProgram();
    if !p0.library { ref p.addSymbol(START_SYMBOL, TEXT, -stubLen, stubLen, true, false); }
    var i = 0;
    while i < p0.symName.len() {
        ref p.addSymbol(p0.symName[i], p0.symSection[i], p0.symOff[i], p0.symSize[i], p0.symFunc[i], p0.symExport[i]);
        i += 1;
    }
    var defs = util.StrMap.new();
    i = 0;
    while i < p.symName.len() {
        if defs.get(p.symName[i]) >= 0 { panic("elf: duplicate symbol {p.symName[i]}"); }
        if p.symSection[i] == TEXT { p.symOff[i] += stubLen; }
        ref defs.put(p.symName[i], i);
        i += 1;
    }
    let ent = defs.get(p0.entry);
    if ent < 0 || p.symSection[ent] != TEXT { panic("elf: entry {p0.entry} is not a defined function"); }

    // GOT slots: every symbol referenced through the GOT.
    var gotSyms = List<str>();
    var gotIndex = util.StrMap.new();
    for r in relocs {
        if elf_arm64.isGOT(a64, r) {
            if gotIndex.get(r.sym) < 0 {
                ref gotIndex.put(r.sym, gotSyms.len());
                ref gotSyms.push(r.sym);
            }
        } else if defs.get(r.sym) < 0 {
            panic("elf: direct reference to undefined symbol {r.sym} (imports must go through the GOT)");
        }
    }

    // Dynamic symbols: imports (undefined) then exports.
    var dynstr = newStrtab();
    var needed = List<str>();
    var hasLibc = false;
    for n in p0.needed {
        if n == DEFAULT_SONAME { hasLibc = true; }
    }
    if !hasLibc { ref needed.push(DEFAULT_SONAME); }
    for n in p0.needed { ref needed.push(n); }
    var neededIdx = List<int>();
    for n in needed { ref neededIdx.push(ref dynstr.add(n)); }
    var runpathIdx = 0;
    if p0.runPath.len() > 0 {
        var rp = StrBuf.new();
        i = 0;
        while i < p0.runPath.len() {
            if i > 0 { ref rp.write(":"); }
            ref rp.write(p0.runPath[i]);
            i += 1;
        }
        runpathIdx = ref dynstr.add(rp.str());
    }
    // dsyms: name, import, defining symbol index
    var dsName = List<str>();
    var dsImport = List<bool>();
    var dsDef = List<int>();
    ref dsName.push("");
    ref dsImport.push(false);
    ref dsDef.push(-1);
    var dynIndex = util.StrMap.new();
    for s in gotSyms {
        if defs.get(s) < 0 && dynIndex.get(s) < 0 {
            ref dynIndex.put(s, dsName.len());
            ref dsName.push(s);
            ref dsImport.push(true);
            ref dsDef.push(-1);
        }
    }
    for s in p0.drSym {
        if defs.get(s) < 0 && dynIndex.get(s) < 0 {
            ref dynIndex.put(s, dsName.len());
            ref dsName.push(s);
            ref dsImport.push(true);
            ref dsDef.push(-1);
        }
    }
    i = 0;
    while i < p.symName.len() {
        if p.symExport[i] {
            ref dynIndex.put(p.symName[i], dsName.len());
            ref dsName.push(p.symName[i]);
            ref dsImport.push(false);
            ref dsDef.push(i);
        }
        i += 1;
    }
    var nameIdx = util.ints(dsName.len(), 0);
    i = 1;
    while i < dsName.len() {
        nameIdx[i] = ref dynstr.add(dsName[i]);
        i += 1;
    }

    // Count dynamic relocations.
    var nRelative = 0;
    for s in gotSyms {
        if defs.get(s) >= 0 { nRelative += 1; }
    }
    for s in p0.drSym {
        if defs.get(s) >= 0 { nRelative += 1; }
    }
    let nRela = gotSyms.len() + p0.drSym.len();

    // Dynamic section entries (values patched after layout).
    var dynTag = List<int>();
    var dynVal = List<int>();
    for n in neededIdx {
        ref dynTag.push(DT_NEEDED);
        ref dynVal.push(n);
    }
    if p0.runPath.len() > 0 {
        ref dynTag.push(DT_RUNPATH);
        ref dynVal.push(runpathIdx);
    }
    if p0.library {
        ref dynTag.push(DT_INIT_ARRAY);
        ref dynVal.push(0);
        ref dynTag.push(DT_INIT_ARRAYSZ);
        ref dynVal.push(8);
        if finiSlot >= 0 {
            ref dynTag.push(DT_FINI_ARRAY);
            ref dynVal.push(0);
            ref dynTag.push(DT_FINI_ARRAYSZ);
            ref dynVal.push(8);
        }
    }
    let dynFixed = dynTag.len();
    // a library is not a PIE (the loader refuses to dlopen one) and has no
    // debugger rendezvous
    let flags1 = if p0.library { DF_1_NOW } else { DF_1_NOW | DF_1_PIE };
    let dbgTag = if p0.library { DT_NULL } else { DT_DEBUG };
    for x in [DT_HASH, 0, DT_STRTAB, 0, DT_SYMTAB, 0, DT_STRSZ, 0, DT_SYMENT, SYM_SIZE, DT_RELA, 0, DT_RELASZ, nRela * RELA_SIZE, DT_RELAENT, RELA_SIZE,
            DT_RELACOUNT, nRelative, DT_FLAGS, DF_BIND_NOW, DT_FLAGS_1, flags1, dbgTag, 0, DT_NULL, 0] {
        if dynTag.len() == dynVal.len() { ref dynTag.push(x); } else { ref dynVal.push(x); }
    }

    // Hash table.
    let nds = dsName.len();
    let nbucket = nds / 2 + 1;
    var hash = util.ints(2 + nbucket + nds, 0);
    hash[0] = nbucket;
    hash[1] = nds;
    i = 1;
    while i < nds {
        let h = elfHash(dsName[i]) % nbucket;
        hash[2 + nbucket + i] = hash[2 + h];
        hash[2 + h] = i;
        i += 1;
    }

    // Layout.
    var L = Layout {
        interpOff: 0, dynsymOff: 0, dynstrOff: 0, hashOff: 0, relaOff: 0, rodataOff: 0, textOff: 0, dynamicOff: 0, gotOff: 0,
        relroOff: 0, dataOff: 0, bssOff: 0, rEnd: 0, rxEnd: 0, relroEnd: 0, rwFileEnd: 0, rwMemEnd: 0, dRX: 0, dRW: 0, dData: 0,
    };
    var off = EHDR_SIZE + NUM_PROG_HEADERS * PHDR_SIZE;
    L.interpOff = off;
    off += interp.len() + 1;
    off = alignUp(off, 8);
    L.dynsymOff = off;
    off += nds * SYM_SIZE;
    L.dynstrOff = off;
    let dynstrBytes = dynstr.buf;
    off += dynstrBytes.len();
    off = alignUp(off, 8);
    L.hashOff = off;
    off += hash.len() * 4;
    off = alignUp(off, 8);
    L.relaOff = off;
    off += nRela * RELA_SIZE;
    let rodataAlign = maxi(p0.rodataAlign, 1);
    off = alignUp(off, rodataAlign);
    L.rodataOff = off;
    off += p0.rodata.len();
    L.rEnd = off;

    // each later segment starts on a page of its own in memory, at the
    // file offset it follows on from
    var fo = alignUp(off, TEXT_ALIGNMENT);
    off = alignUp(off, pageSize) + fo % pageSize;
    L.dRX = off - fo;
    L.textOff = off;
    off += text.len();
    L.rxEnd = off;

    fo = alignUp(off - L.dRX, 8);
    off = alignUp(off, pageSize) + fo % pageSize;
    L.dRW = off - fo;
    L.dynamicOff = off;
    off += dynTag.len() * DYN_SIZE;
    off = alignUp(off, 8);
    L.gotOff = off;
    off += gotSyms.len() * 8;
    off = alignUp(off, maxi(p0.relroAlign, 1));
    L.relroOff = off;
    off += p0.relro.len();
    L.relroEnd = off;
    // .data and .bss: a page past the RELRO part, which is made read-only
    fo = alignUp(off - L.dRW, maxi(p0.dataAlign, 1));
    L.dataOff = alignUp(off, pageSize) + fo % pageSize;
    L.dData = L.dataOff - fo;
    off = L.dataOff + p0.data.len();
    L.rwFileEnd = off - L.dData;
    L.bssOff = alignUp(off, maxi(p0.bssAlign, 1));
    L.rwMemEnd = L.bssOff + p0.bssSize;

    // Patch code relocations.
    for r in relocs {
        let P = L.textOff + r.off;
        var S = 0;
        if elf_arm64.isGOT(a64, r) {
            S = L.gotOff + gotIndex.get(r.sym) * 8;
        } else {
            let d = defs.get(r.sym);
            if d >= 0 { S = secBase(L, p.symSection[d]) + p.symOff[d]; }
        }
        if a64 {
            let e = elf_arm64.apply(ref text, r, P, S);
            if e != "" { panic(e); }
            continue;
        }
        let v = S + r.addend - P;
        if v < -2147483648 || v >= 2147483648 { panic("elf: relocation to {r.sym} out of range"); }
        put32(ref text, r.off, v);
    }

    // Dynamic relocations: RELATIVE first.
    var relOff = List<int>();
    var relInfo = List<int>();
    var relAdd = List<int>();
    var absOff = List<int>();
    var absInfo = List<int>();
    var absAdd = List<int>();
    i = 0;
    while i < gotSyms.len() {
        let s = gotSyms[i];
        let slot = L.gotOff + i * 8;
        let d = defs.get(s);
        if d >= 0 {
            ref relOff.push(slot);
            ref relInfo.push(relDynRel);
            ref relAdd.push(secBase(L, p.symSection[d]) + p.symOff[d]);
        } else {
            ref absOff.push(slot);
            ref absInfo.push((dynIndex.get(s) << 32) | relDynGlob);
            ref absAdd.push(0);
        }
        i += 1;
    }
    var relro = p0.relro;
    var data = p0.data;
    i = 0;
    while i < p0.drSym.len() {
        let sec = p0.drSection[i];
        let roff = p0.drOff[i];
        if sec != RELRO && sec != DATA { panic("elf: data relocation in section {sectionName(sec)}"); }
        let blen = if sec == RELRO { relro.len() } else { data.len() };
        if roff < 0 || roff + 8 > blen { panic("elf: data relocation at {roff} out of bounds"); }
        let where = secBase(L, sec) + roff;
        let d = defs.get(p0.drSym[i]);
        if d >= 0 {
            let a = secBase(L, p.symSection[d]) + p.symOff[d];
            ref relOff.push(where);
            ref relInfo.push(relDynRel);
            ref relAdd.push(a + p0.drAddend[i]);
            if sec == RELRO { put64(ref relro, roff, a + p0.drAddend[i]); } else { put64(ref data, roff, a + p0.drAddend[i]); }
        } else {
            ref absOff.push(where);
            ref absInfo.push((dynIndex.get(p0.drSym[i]) << 32) | relDynAbs);
            ref absAdd.push(p0.drAddend[i]);
        }
        i += 1;
    }
    // stable sort of the RELATIVE ones by offset
    var order = List<int>();
    i = 0;
    while i < relOff.len() {
        var j = order.len();
        ref order.push(i);
        while j > 0 && relOff[order[j - 1]] > relOff[i] {
            order[j] = order[j - 1];
            j -= 1;
        }
        order[j] = i;
        i += 1;
    }

    // Patch dynamic entries.
    i = dynFixed;
    while i < dynTag.len() {
        let tag = dynTag[i];
        if tag == DT_HASH { dynVal[i] = L.hashOff; }
        else if tag == DT_STRTAB { dynVal[i] = L.dynstrOff; }
        else if tag == DT_SYMTAB { dynVal[i] = L.dynsymOff; }
        else if tag == DT_STRSZ { dynVal[i] = dynstrBytes.len(); }
        else if tag == DT_RELA { dynVal[i] = L.relaOff; }
        i += 1;
    }
    // a library's init/fini pointer slots, before the fixed entries
    i = 0;
    while i < dynFixed {
        if dynTag[i] == DT_INIT_ARRAY { dynVal[i] = secBase(L, RELRO) + initSlot; }
        else if dynTag[i] == DT_FINI_ARRAY { dynVal[i] = secBase(L, RELRO) + finiSlot; }
        i += 1;
    }

    // Write the image.
    var img = List<u8>.withCapacity(L.rwFileEnd);
    appendZeros(ref img, L.rwFileEnd);
    i = 0;
    while i < interp.len() {
        img[L.interpOff + i] = interp.byteAt(i);
        i += 1;
    }
    i = 1;
    while i < nds {
        let o = L.dynsymOff + i * SYM_SIZE;
        put32(ref img, o, nameIdx[i]);
        if dsImport[i] {
            var typ = STT_FUNC;
            if p0.importData.get(dsName[i]) >= 0 { typ = STT_OBJECT; }
            let bind = if p0.weakImports.get(dsName[i]) >= 0 { STB_WEAK } else { STB_GLOBAL };
            img[o + 4] = u8((bind << 4) | typ);
        } else {
            let d = dsDef[i];
            var typ = STT_OBJECT;
            if p.symFunc[d] { typ = STT_FUNC; }
            img[o + 4] = u8((STB_GLOBAL << 4) | typ);
            put16(ref img, o + 6, secIndex(p.symSection[d]));
            let dd = defs.get(dsName[i]);
            put64(ref img, o + 8, secBase(L, p.symSection[dd]) + p.symOff[dd]);
            put64(ref img, o + 16, p.symSize[d]);
        }
        i += 1;
    }
    copyAt(ref img, L.dynstrOff, dynstrBytes);
    i = 0;
    while i < hash.len() {
        put32(ref img, L.hashOff + i * 4, hash[i]);
        i += 1;
    }
    var ri = 0;
    i = 0;
    while i < order.len() {
        let k = order[i];
        let o = L.relaOff + ri * RELA_SIZE;
        put64(ref img, o, relOff[k]);
        put64(ref img, o + 8, relInfo[k]);
        put64(ref img, o + 16, relAdd[k]);
        ri += 1;
        i += 1;
    }
    i = 0;
    while i < absOff.len() {
        let o = L.relaOff + ri * RELA_SIZE;
        put64(ref img, o, absOff[i]);
        put64(ref img, o + 8, absInfo[i]);
        put64(ref img, o + 16, absAdd[i]);
        ri += 1;
        i += 1;
    }
    copyAt(ref img, L.rodataOff, p0.rodata);
    copyAt(ref img, fileOff(L, L.textOff), text);
    i = 0;
    while i < dynTag.len() {
        let o = fileOff(L, L.dynamicOff) + i * DYN_SIZE;
        put64(ref img, o, dynTag[i]);
        put64(ref img, o + 8, dynVal[i]);
        i += 1;
    }
    copyAt(ref img, fileOff(L, L.relroOff), relro);
    copyAt(ref img, fileOff(L, L.dataOff), data);
    // PC-relative data relocations
    i = 0;
    while i < p0.xrSym.len() {
        let sec = p0.xrSection[i];
        let size = if sec == RODATA { p0.rodata.len() } else if sec == RELRO { relro.len() } else if sec == DATA { data.len() } else { 0 };
        let n = if p0.xrKind[i] == XR_PC64 { 8 } else { 4 };
        if p0.xrOff[i] < 0 || p0.xrOff[i] + n > size { panic("elf: PC-relative data relocation at {p0.xrOff[i]} in {sectionName(sec)} out of bounds"); }
        let d = defs.get(p0.xrSym[i]);
        if d < 0 { panic("elf: PC-relative data relocation to undefined symbol {p0.xrSym[i]}"); }
        let P = secBase(L, sec) + p0.xrOff[i];
        let v = secBase(L, p.symSection[d]) + p.symOff[d] + p0.xrAddend[i] - P;
        if n == 4 {
            if v < -2147483648 || v >= 2147483648 { panic("elf: PC-relative data relocation to {p0.xrSym[i]} out of range"); }
            put32(ref img, fileOff(L, P), v);
        } else {
            put64(ref img, fileOff(L, P), v);
        }
        i += 1;
    }

    // Static symbol table (for debuggers and profilers).
    var strt = newStrtab();
    var symtab = List<u8>();
    appendZeros(ref symtab, SYM_SIZE);
    var nLocal = 1;
    i = 0;
    while i < p.symName.len() {
        if !p.symExport[i] && p.symName[i] != START_SYMBOL {
            writeSym(ref symtab, ref strt, p, L, defs, i, STB_LOCAL);
            nLocal += 1;
        }
        i += 1;
    }
    i = 0;
    while i < p.symName.len() {
        if p.symExport[i] || p.symName[i] == START_SYMBOL { writeSym(ref symtab, ref strt, p, L, defs, i, STB_GLOBAL); }
        i += 1;
    }
    var shstr = newStrtab();
    let symtabOff = img.len();
    appendBytes(ref img, symtab);
    let strtabOff = img.len();
    appendBytes(ref img, strt.buf);
    var sh = Shdrs {
        name: List<str>(), typ: List<int>(), flags: List<int>(), addr: List<int>(), off: List<int>(), size: List<int>(),
        link: List<int>(), info: List<int>(), align: List<int>(), entsize: List<int>(),
    };
    ref sh.add("", 0, 0, 0, 0, 0, 0, 0, 0, 0);
    ref sh.add(".interp", SHT_PROGBITS, SHF_ALLOC, L.interpOff, L.interpOff, interp.len() + 1, 0, 0, 1, 0);
    ref sh.add(".dynsym", SHT_DYNSYM, SHF_ALLOC, L.dynsymOff, L.dynsymOff, nds * SYM_SIZE, SH_DYNSTR, 1, 8, SYM_SIZE);
    ref sh.add(".dynstr", SHT_STRTAB, SHF_ALLOC, L.dynstrOff, L.dynstrOff, dynstrBytes.len(), 0, 0, 1, 0);
    ref sh.add(".hash", SHT_HASH, SHF_ALLOC, L.hashOff, L.hashOff, hash.len() * 4, SH_DYNSYM, 0, 8, 4);
    ref sh.add(".rela.dyn", SHT_RELA, SHF_ALLOC, L.relaOff, L.relaOff, nRela * RELA_SIZE, SH_DYNSYM, 0, 8, RELA_SIZE);
    ref sh.add(".rodata", SHT_PROGBITS, SHF_ALLOC, L.rodataOff, L.rodataOff, p0.rodata.len(), 0, 0, rodataAlign, 0);
    ref sh.add(".text", SHT_PROGBITS, SHF_ALLOC | SHF_EXECINSTR, L.textOff, fileOff(L, L.textOff), text.len(), 0, 0, TEXT_ALIGNMENT, 0);
    ref sh.add(".dynamic", SHT_DYNAMIC, SHF_ALLOC | SHF_WRITE, L.dynamicOff, fileOff(L, L.dynamicOff), dynTag.len() * DYN_SIZE, SH_DYNSTR, 0, 8, DYN_SIZE);
    ref sh.add(".got", SHT_PROGBITS, SHF_ALLOC | SHF_WRITE, L.gotOff, fileOff(L, L.gotOff), gotSyms.len() * 8, 0, 0, 8, 8);
    ref sh.add(".data.rel.ro", SHT_PROGBITS, SHF_ALLOC | SHF_WRITE, L.relroOff, fileOff(L, L.relroOff), p0.relro.len(), 0, 0, maxi(p0.relroAlign, 1), 0);
    ref sh.add(".data", SHT_PROGBITS, SHF_ALLOC | SHF_WRITE, L.dataOff, fileOff(L, L.dataOff), p0.data.len(), 0, 0, maxi(p0.dataAlign, 1), 0);
    ref sh.add(".bss", SHT_NOBITS, SHF_ALLOC | SHF_WRITE, L.bssOff, fileOff(L, L.bssOff), p0.bssSize, 0, 0, maxi(p0.bssAlign, 1), 0);
    ref sh.add(".symtab", SHT_SYMTAB, 0, 0, symtabOff, symtab.len(), SH_STRTAB, nLocal, 8, SYM_SIZE);
    ref sh.add(".strtab", SHT_STRTAB, 0, 0, strtabOff, strt.buf.len(), 0, 0, 1, 0);
    ref sh.add(".shstrtab", SHT_STRTAB, 0, 0, 0, 0, 0, 0, 1, 0);
    var nameOff = List<int>();
    for n in sh.name { ref nameOff.push(ref shstr.add(n)); }
    if p0.hasDebug {
        // DWARF: non-allocated sections after the section names' table
        let secs = dwarf.DWARF(ref p0.debug, L.textOff + stubLen);
        i = 0;
        while i < secs.names.len() {
            ref sh.add(secs.names[i], SHT_PROGBITS, 0, 0, img.len(), secs.data[i].len(), 0, 0, 1, 0);
            ref nameOff.push(ref shstr.add(secs.names[i]));
            appendBytes(ref img, secs.data[i]);
            i += 1;
        }
    }
    sh.off[SH_SHSTRTAB] = img.len();
    sh.size[SH_SHSTRTAB] = shstr.buf.len();
    appendBytes(ref img, shstr.buf);
    while img.len() % 8 != 0 { ref img.push(u8(0)); }
    let shoff = img.len();
    i = 0;
    while i < sh.name.len() {
        var e = List<u8>();
        appendZeros(ref e, SHDR_SIZE);
        put32(ref e, 0, nameOff[i]);
        put32(ref e, 4, sh.typ[i]);
        put64(ref e, 8, sh.flags[i]);
        put64(ref e, 16, sh.addr[i]);
        put64(ref e, 24, sh.off[i]);
        put64(ref e, 32, sh.size[i]);
        put32(ref e, 40, sh.link[i]);
        put32(ref e, 44, sh.info[i]);
        put64(ref e, 48, sh.align[i]);
        put64(ref e, 56, sh.entsize[i]);
        appendBytes(ref img, e);
        i += 1;
    }

    // ELF header.
    let ident = [127, 69, 76, 70, 2, 1, 1, 0];
    i = 0;
    while i < 8 {
        img[i] = u8(ident[i]);
        i += 1;
    }
    put16(ref img, 16, EHDR_TYPE_DYN);
    put16(ref img, 18, machine);
    put32(ref img, 20, 1);
    put64(ref img, 24, if p0.library { 0 } else { L.textOff });
    put64(ref img, 32, EHDR_SIZE);
    put64(ref img, 40, shoff);
    put32(ref img, 48, 0);
    put16(ref img, 52, EHDR_SIZE);
    put16(ref img, 54, PHDR_SIZE);
    put16(ref img, 56, NUM_PROG_HEADERS);
    put16(ref img, 58, SHDR_SIZE);
    put16(ref img, 60, sh.name.len());
    put16(ref img, 62, SH_SHSTRTAB);

    // Program headers.
    let phSize = NUM_PROG_HEADERS * PHDR_SIZE;
    ph(ref img, 0, PT_PHDR, PF_R, EHDR_SIZE, EHDR_SIZE, phSize, phSize, 8);
    if p0.library {
        ph(ref img, 1, PT_NULL, 0, 0, 0, 0, 0, 0);
    } else {
        ph(ref img, 1, PT_INTERP, PF_R, L.interpOff, L.interpOff, interp.len() + 1, interp.len() + 1, 1);
    }
    ph(ref img, 2, PT_LOAD, PF_R, 0, 0, L.rEnd, L.rEnd, pageSize);
    ph(ref img, 3, PT_LOAD, PF_R | PF_X, fileOff(L, L.textOff), L.textOff, L.rxEnd - L.textOff, L.rxEnd - L.textOff, pageSize);
    // in memory the RELRO part runs to the page end PT_GNU_RELRO protects
    // to, so a kernel with smaller pages than pageSize (16 KiB on arm64)
    // has it mapped
    ph(ref img, 4, PT_LOAD, PF_R | PF_W, fileOff(L, L.dynamicOff), L.dynamicOff, L.relroEnd - L.dynamicOff, alignUp(L.relroEnd, pageSize) - L.dynamicOff, pageSize);
    if L.rwMemEnd > L.dataOff {
        ph(ref img, 5, PT_LOAD, PF_R | PF_W, fileOff(L, L.dataOff), L.dataOff, p0.data.len(), L.rwMemEnd - L.dataOff, pageSize);
    } else {
        // no .data or .bss: an unused entry
        ph(ref img, 5, PT_NULL, 0, 0, 0, 0, 0, 0);
    }
    ph(ref img, 6, PT_DYNAMIC, PF_R | PF_W, fileOff(L, L.dynamicOff), L.dynamicOff, dynTag.len() * DYN_SIZE, dynTag.len() * DYN_SIZE, 8);
    ph(ref img, 7, PT_GNU_STACK, PF_R | PF_W, 0, 0, 0, 0, 16);
    let relroSize = alignUp(L.relroEnd, pageSize) - L.dynamicOff;
    ph(ref img, 8, PT_GNU_RELRO, PF_R, fileOff(L, L.dynamicOff), L.dynamicOff, relroSize, relroSize, 1);
    // PT_GNU_STACK has no address
    let o = EHDR_SIZE + 7 * PHDR_SIZE;
    put64(ref img, o + 8, 0);
    put64(ref img, o + 16, 0);
    put64(ref img, o + 24, 0);
    img
}

fn ph(ref List<u8> img, int i, int typ, int flags, int off, int addr, int filesz, int memsz, int align) {
    let o = EHDR_SIZE + i * PHDR_SIZE;
    put32(ref img, o, typ);
    put32(ref img, o + 4, flags);
    put64(ref img, o + 8, off);
    put64(ref img, o + 16, addr);
    put64(ref img, o + 24, addr);
    put64(ref img, o + 32, filesz);
    put64(ref img, o + 40, memsz);
    put64(ref img, o + 48, align);
}
