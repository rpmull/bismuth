// pe: writes x86-64 Windows executables (PE32+) (a port of
// compiler/pe/pe.go). It is the Windows twin of melf, linking the same
// elf.Program: it lays out code and data, resolves code relocations,
// builds the import tables (the IAT is the GOT: imported functions are
// called through it), base relocations for absolute pointers (ASLR), and
// supplies the entry stub that calls main and then the C runtime's exit.
// Static C code (mpe/coff.bi) is merged into the Program first, and what
// it needs beyond the Program (Extra) is laid out here: its other
// relocations, the exception directory of its .pdata, thread-local
// storage and static constructors.
//
// Sections:
//
//	.text   entry stub, then code                       (RX)
//	.rdata  read-only data, import directory and names  (R)
//	.pdata  C code's unwind table (exception directory) (R)
//	.data   IAT, local GOT, relro data, data, then bss  (RW)
//	.tls    C code's thread-local template, if any      (RW)
//	.rsrc   resources: manifest, icon, version (rsrc.bi) (R)
//	.reloc  base relocations                            (R, discardable)

import util;
import mx86.x86;
import mx86.asm;
import mx86.insts;
import melf.elf;
import mdbg.dbg;
import mdbg.pdb;
import mpe.rsrc;
import mpe.efi;
import mpe.efi_arm64;
import melf.elf_arm64;

const IMAGE_BASE = 5368709120;
const SECT_ALIGN = 4096;
const FILE_ALIGN = 512;
const STACK_RESERVE = 8388608;
const STACK_COMMIT = 65536;
const HEAP_RESERVE = 1048576;
const HEAP_COMMIT = 4096;
const DOS_HEADER_SIZE = 64;
const COFF_SIZE = 20;
const OPT_SIZE = 240;
const SECT_HDR_SIZE = 40;
const NUM_DIRS = 16;

// CRT is the DLL for C runtime imports with no library of their own.
const CRT = "ucrtbase.dll";

const SCN_CODE = 32;
const SCN_INIT_DATA = 64;
const SCN_DISCARD = 33554432;
const SCN_EXEC = 536870912;
const SCN_READ = 1073741824;
const SCN_WRITE = 2147483648;
const REL_BASED_ABS = 0;
const REL_BASED_DIR = 10;
const DIR_EXPORT = 0;
const DIR_IMPORT = 1;
const DIR_EXCEPTION = 3;
const DIR_BASE_RELOC = 5;
const DIR_DEBUG = 6;
const DIR_TLS = 9;
const DIR_IAT = 12;

// pdbAge is the age of every PDB written: each build writes a new one.
const PDB_AGE = 1;

fn hasByte(view str s, int c) : bool {
    var i = 0;
    while i < s.len() {
        if int(s.byteAt(i)) == c { return true; }
        i += 1;
    }
    false
}

fn lower(view str s) : str {
    var sb = StrBuf.new();
    var i = 0;
    while i < s.len() {
        let b = int(s.byteAt(i));
        if b >= 65 && b <= 90 { ref sb.writeByte(u8(b + 32)); } else { ref sb.writeByte(u8(b)); }
        i += 1;
    }
    sb.str()
}

// dllName maps a library as the frontend names it to the DLL to import
// from: the C runtime for libc, libm or none, else the name with .dll
// added when it has no extension.
fn dllName(view str lib) : str {
    if lib == "" || lib == "c" || lib == "m" || lib == "libc.so.6" || lib == "libm.so.6" || lib == "libc" || lib == "libm" { return CRT; }
    if !hasByte(lib, 46) { return "{lower(lib)}.dll"; }
    lib
}

fn alignUp(int x, int a) : int {
    if a <= 1 { return x; }
    (x + a - 1) & -a
}

fn maxi(int a, int b) : int { if a > b { a } else { b } }

// startStub assembles the process entry: the linked C objects'
// constructors (Extra.ctors), main(0, NULL), then exit(main's result).
fn startStub(str entry, view List<str> ctors) : asm.Asm {
    var a = asm.newAsm();
    ref a.alu(insts.SUB, 8, x86.R(x86.RSP), x86.Imm(40));
    for c in ctors { ref a.callSym(c); }
    ref a.alu(insts.XOR, 4, x86.R(x86.RCX), x86.R(x86.RCX));
    ref a.alu(insts.XOR, 4, x86.R(x86.RDX), x86.R(x86.RDX));
    ref a.callSym(entry);
    ref a.mov(4, x86.R(x86.RCX), x86.R(x86.RAX));
    ref a.callInd(x86.M(x86.gotSym("exit")));
    ref a.int3();
    ref a.align(16);
    ref a.finish();
    a
}

// strLess is Go's string order (bytewise).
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

fn sortStrs(ref List<str> xs) {
    var i = 1;
    while i < xs.len() {
        let x = xs[i];
        var j = i;
        while j > 0 && strLess(x, xs[j - 1]) {
            xs[j] = xs[j - 1];
            j -= 1;
        }
        xs[j] = x;
        i += 1;
    }
}

// TLS is the section of a symbol in the thread-local storage template
// (the .tls section, made of linked C objects' .tls$ sections), PDATA of
// one in the unwind table (.pdata); elf's sections are 0 (TEXT) to 4
// (BSS).
const TLS = 5;
const PDATA = 6;

// isImageBase reports whether a symbol names the image's own base address
// (MSVC's __ImageBase, mingw's __image_base__), at RVA 0.
fn isImageBase(view str s) : bool { s == "__ImageBase" || s == "__image_base__" }

// Extra relocation kinds (Extra.r*), for C objects' COFF relocations the
// elf.Program has no form for.
const XK_ADDR64 = 0;   // the address S + A, 64-bit (with a base relocation)
const XK_ADDR32NB = 1; // the RVA S + A, 32-bit
const XK_SECREL = 2;   // S + A less the start of S's section, 32-bit
const XK_SECTION = 3;  // the 1-based index of S's section, 16-bit

// Extra is what linked static C code (mpe/coff.bi) adds to an executable
// beyond the elf.Program:
//
//   - r*: relocations by section (elf.TEXT and so on, or TLS) and offset
//     there, kind (XK_*), symbol and addend
//   - pdata: the objects' .pdata (RUNTIME_FUNCTION entries), the
//     exception directory once sorted
//   - tls: the thread-local storage template, with tlsIndex naming the
//     _tls_index variable and tlsCallbacks the functions of .CRT$XL*;
//     hasTls makes the .tls section and TLS directory
//   - ctors: functions the entry stub calls before main (static
//     constructors)
//   - importDll: the DLL (an index into dlls) of a symbol the objects
//     import that the Bismuth program does not
struct Extra {
    List<int> rSection;
    List<int> rOff;
    List<int> rKind;
    List<str> rSym;
    List<int> rAddend;
    List<u8> pdata;
    bool hasTls;
    List<u8> tls;
    int tlsAlign;
    str tlsIndex;
    List<str> tlsCallbacks;
    List<str> ctors;
    util.StrMap importDll;
    List<str> dlls;
}

fn newExtra() : Extra {
    Extra {
        rSection: List<int>(), rOff: List<int>(), rKind: List<int>(), rSym: List<str>(), rAddend: List<int>(), pdata: List<u8>(),
        hasTls: false, tls: List<u8>(), tlsAlign: 1, tlsIndex: "", tlsCallbacks: List<str>(), ctors: List<str>(), importDll: util.StrMap.new(),
        dlls: List<str>(),
    }
}

impl Extra {
    fn addReloc(ref self, int section, int off, int kind, str sym, int addend) {
        ref self.rSection.push(section);
        ref self.rOff.push(off);
        ref self.rKind.push(kind);
        ref self.rSym.push(sym);
        ref self.rAddend.push(addend);
    }

    // setImport records the DLL an imported symbol comes from (the first
    // one recorded stays).
    fn setImport(ref self, view str sym, view str dll) {
        if self.importDll.get(sym) >= 0 { return; }
        var d = -1;
        var i = 0;
        while i < self.dlls.len() {
            if lower(self.dlls[i]) == lower(dll) { d = i; }
            i += 1;
        }
        if d < 0 {
            d = self.dlls.len();
            ref self.dlls.push("{dll}");
        }
        ref self.importDll.put(sym, d);
    }
}

// Config holds the image settings beyond the program itself.
struct Config {
    bool gui;
    rsrc.Resources resources;
    str pdbName;
    Extra extra;
    // library: a DLL (bic build --library): the entry is DllMain itself,
    // and the export c fns are in an export directory under dllName
    bool library = false;
    str dllName = "";
    // efi: an EFI application (bic build --target uefi): subsystem
    // EFI_APPLICATION, efi.stub's entry and helpers, and no imports
    bool efi = false;
}

fn newConfig() : Config { Config { gui: false, resources: rsrc.newResources(), pdbName: "", extra: newExtra() } }

fn put16(ref List<u8> b, int o, int v) {
    b[o] = u8(v & 255);
    b[o + 1] = u8((v >> 8) & 255);
}

fn put32(ref List<u8> b, int o, int v) {
    put16(ref b, o, v);
    put16(ref b, o + 2, v >> 16);
}

fn put64(ref List<u8> b, int o, int v) {
    put32(ref b, o, v);
    put32(ref b, o + 4, v >> 32);
}

fn appendZeros(ref List<u8> b, int n) {
    var i = 0;
    while i < n {
        ref b.push(u8(0));
        i += 1;
    }
}

fn appendStr(ref List<u8> b, view str s) {
    var i = 0;
    while i < s.len() {
        ref b.push(s.byteAt(i));
        i += 1;
    }
}

fn pad(ref List<u8> b, int a) {
    while b.len() % a != 0 { ref b.push(u8(0)); }
}

// Linked is the image and, with debug information, its PDB.
struct Linked {
    List<u8> img;
    List<u8> pdb;
    str err = "";
}

// Layout is where the program's sections went: section RVAs, and the
// offsets of relro, data and bss within .data.
struct Layout {
    int textRVA;
    int rdataRVA;
    int pdataRVA;
    int dataRVA;
    int tlsRVA;
    int dataIdx;      // 1-based section numbers
    int tlsIdx;
    int relroOff;
    int dataOff;
    int bssOff;
    int stubLen;
}

// linkDebug produces the executable image and, when the program has debug
// information, its PDB (Go's LinkDebug). libNames/libLibs give each
// imported symbol's library as the frontend names it. Errors panic.
fn linkDebug(ref elf.Program p, view util.StrMap libIdx, view List<str> libLibs, view Config cfg) : Linked {
    if p.entry == "" { panic("pe: no entry function"); }
    var sa = asm.newAsm();
    var stubNames = List<str>();
    var stubOffs = List<int>();
    let a64 = p.arch == elf.ARM64;
    if a64 && !cfg.efi { panic("pe: AArch64 images are EFI applications only so far"); }
    if cfg.efi {
        let es = if a64 { efi_arm64.stubARM64(p.entry) } else { efi.stub(p.entry) };
        sa = es.a;
        stubNames = es.names;
        stubOffs = es.offs;
    } else {
        sa = startStub(p.entry, cfg.extra.ctors);
    }
    if sa.err != "" { panic(sa.err); }
    var stub = sa.buf;
    // code a linked C object aligns beyond 16 bytes keeps its alignment
    if p.textAlign > 16 {
        while stub.len() % p.textAlign != 0 { ref stub.push(u8(204)); }
    }
    let stubLen = stub.len();
    var text = List<u8>.withCapacity(stubLen + p.text.len());
    for b in stub { ref text.push(b); }
    for b in p.text { ref text.push(b); }
    var relocs = List<x86.Reloc>();
    for r in sa.relocs { ref relocs.push(r); }
    for r0 in p.textRelocs {
        var r = r0;
        r.off += stubLen;
        ref relocs.push(r);
    }

    // the EFI helpers, defined in the stub (their offsets move up by
    // stubLen below with the program's own code)
    var si = 0;
    while si < stubNames.len() {
        ref p.addSymbol(stubNames[si], elf.TEXT, stubOffs[si] - stubLen, 1, true, false);
        si += 1;
    }
    var defs = util.StrMap.new();
    var symOff = p.symOff;
    var i = 0;
    while i < p.symName.len() {
        if defs.get(p.symName[i]) >= 0 { panic("pe: duplicate symbol {p.symName[i]}"); }
        if p.symSection[i] == elf.TEXT { symOff[i] += stubLen; }
        ref defs.put(p.symName[i], i);
        i += 1;
    }
    let ent = defs.get(p.entry);
    if ent < 0 || p.symSection[ent] != elf.TEXT { panic("pe: entry {p.entry} is not a defined function"); }

    // Slots referenced through the GOT: imports go to the IAT, defined
    // symbols to local slots holding their (relocated) address.
    var localGOT = List<str>();
    var localIdx = util.StrMap.new();
    var dllIdx = util.StrMap.new();
    var dllNames = List<str>();
    var dllFuncs = List<List<str>>();
    var imported = util.StrMap.new();
    for r in relocs {
        if !elf_arm64.isGOT(a64, r) {
            if defs.get(r.sym) < 0 && !isImageBase(r.sym) { panic("pe: direct reference to undefined symbol {r.sym} (imports must go through the GOT)"); }
            continue;
        }
        if defs.get(r.sym) >= 0 {
            if localIdx.get(r.sym) < 0 {
                ref localIdx.put(r.sym, localGOT.len());
                ref localGOT.push(r.sym);
            }
            continue;
        }
        if cfg.efi {
            return Linked { img: List<u8>(), pdb: List<u8>(), err: "{r.sym} is called but not defined: an EFI application imports nothing (std/core/sys_uefi.bi defines the C library functions std needs; define this one with export c fn, or don't call it)" };
        }
        if p.importData.get(r.sym) >= 0 { panic("pe: imported data object {r.sym} is not supported on Windows"); }
        if imported.get(r.sym) >= 0 { continue; }
        ref imported.put(r.sym, 1);
        let li = libIdx.get(r.sym);
        var name = "";
        if li >= 0 {
            name = dllName(libLibs[li]);
        } else {
            // an import of linked C code's own
            let xi = cfg.extra.importDll.get(r.sym);
            name = if xi >= 0 { cfg.extra.dlls[xi] } else { dllName("") };
        }
        var d = dllIdx.get(name);
        if d < 0 {
            d = dllNames.len();
            ref dllIdx.put(name, d);
            ref dllNames.push(name);
            ref dllFuncs.push(List<str>());
        }
        ref dllFuncs[d].push(r.sym);
    }
    for s in p.drSym {
        if defs.get(s) < 0 && !isImageBase(s) { panic("pe: data pointer to imported symbol {s} is not supported on Windows"); }
    }
    // the DLLs sorted by name, their functions sorted
    var order = List<int>();
    i = 0;
    while i < dllNames.len() {
        sortStrs(ref dllFuncs[i]);
        var j = order.len();
        ref order.push(i);
        while j > 0 && strLess(dllNames[i], dllNames[order[j - 1]]) {
            order[j] = order[j - 1];
            j -= 1;
        }
        order[j] = i;
        i += 1;
    }
    var dlls = List<str>();
    var funcs = List<List<str>>();
    for k in order {
        ref dlls.push(dllNames[k]);
        ref funcs.push(dllFuncs[k]);
    }

    // .rdata: rodata, then the import directory, lookup tables, hint/name
    // entries and DLL names (offsets within the section).
    var rdata = p.rodata;
    pad(ref rdata, 8);
    let importDirOff = rdata.len();
    let importDirSize = 20 * (dlls.len() + 1);
    appendZeros(ref rdata, importDirSize);
    var iltOff = List<int>();
    i = 0;
    while i < dlls.len() {
        ref iltOff.push(rdata.len());
        appendZeros(ref rdata, 8 * (funcs[i].len() + 1));
        i += 1;
    }
    var hintOff = util.StrMap.new();
    for fs in funcs {
        for f in fs {
            pad(ref rdata, 2);
            ref hintOff.put(f, rdata.len());
            appendZeros(ref rdata, 2);
            appendStr(ref rdata, f);
            ref rdata.push(u8(0));
        }
    }
    var nameOff = List<int>();
    for d in dlls {
        ref nameOff.push(rdata.len());
        appendStr(ref rdata, d);
        ref rdata.push(u8(0));
    }
    // a DLL's export directory (IMAGE_EXPORT_DIRECTORY), its address,
    // name pointer and ordinal tables, then the names: filled in once
    // the functions' RVAs are known
    var exports = List<str>();
    if cfg.library {
        i = 0;
        while i < p.symName.len() {
            if p.symExport[i] && p.symName[i] != p.entry { ref exports.push(p.symName[i]); }
            i += 1;
        }
        // the loader binary-searches the name table
        sortStrs(ref exports);
    }
    var exportDirOff = -1;
    var exportSize = 0;
    var eatOff = 0;
    var enptOff = 0;
    var eordOff = 0;
    var exportNameOff = List<int>();
    var dllNameOff = 0;
    if cfg.library {
        pad(ref rdata, 4);
        exportDirOff = rdata.len();
        appendZeros(ref rdata, 40);
        eatOff = rdata.len();
        appendZeros(ref rdata, 4 * exports.len());
        enptOff = rdata.len();
        appendZeros(ref rdata, 4 * exports.len());
        eordOff = rdata.len();
        appendZeros(ref rdata, 2 * exports.len());
        for e in exports {
            ref exportNameOff.push(rdata.len());
            appendStr(ref rdata, e);
            ref rdata.push(u8(0));
        }
        dllNameOff = rdata.len();
        appendStr(ref rdata, cfg.dllName);
        ref rdata.push(u8(0));
        exportSize = rdata.len() - exportDirOff;
    }
    // with debug information: a CodeView debug directory entry naming the
    // PDB (RSDS: GUID, age, file name)
    var guid = List<u8>();
    var debugDirOff = -1;
    var rsdsOff = 0;
    var rsdsLen = 0;
    if p.hasDebug {
        var parts = List<u8>();
        for b in p.text { ref parts.push(b); }
        for b in p.rodata { ref parts.push(b); }
        for b in p.data { ref parts.push(b); }
        appendStr(ref parts, cfg.pdbName);
        guid = pdb.pdbGUID(parts);
        pad(ref rdata, 4);
        debugDirOff = rdata.len();
        appendZeros(ref rdata, 28);
        rsdsOff = rdata.len();
        appendStr(ref rdata, "RSDS");
        for b in guid { ref rdata.push(b); }
        appendZeros(ref rdata, 4);
        put32(ref rdata, rdata.len() - 4, PDB_AGE);
        appendStr(ref rdata, cfg.pdbName);
        ref rdata.push(u8(0));
        rsdsLen = rdata.len() - rsdsOff;
    }

    // .data: IAT, local GOT, relro, data, the TLS directory; bss after the
    // file bytes.
    var data = List<u8>();
    var iatOff = List<int>();
    var iatSlot = util.StrMap.new();
    i = 0;
    while i < dlls.len() {
        ref iatOff.push(data.len());
        var j = 0;
        while j < funcs[i].len() {
            ref iatSlot.put(funcs[i][j], iatOff[i] + 8 * j);
            j += 1;
        }
        appendZeros(ref data, 8 * (funcs[i].len() + 1));
        i += 1;
    }
    let iatSize = data.len();
    let localGOTOff = data.len();
    appendZeros(ref data, 8 * localGOT.len());
    pad(ref data, maxi(p.relroAlign, 1));
    let relroOff = data.len();
    for b in p.relro { ref data.push(b); }
    pad(ref data, maxi(p.dataAlign, 1));
    let dataOff = data.len();
    for b in p.data { ref data.push(b); }
    // the TLS directory (IMAGE_TLS_DIRECTORY64) and its null-terminated
    // array of callbacks, both pointers relocated below
    let hasTls = cfg.extra.hasTls;
    var tlsDirOff = 0;
    var tlsCbOff = 0;
    if hasTls {
        pad(ref data, 8);
        tlsDirOff = data.len();
        appendZeros(ref data, 40);
        tlsCbOff = data.len();
        appendZeros(ref data, 8 * (cfg.extra.tlsCallbacks.len() + 1));
    }
    let bssOff = alignUp(data.len(), maxi(p.bssAlign, 1));
    let dataVirt = bssOff + p.bssSize;
    var tls = cfg.extra.tls;
    // a TLS directory with callbacks only (std's, or a C object's .CRT$XL*)
    // still gets a template, as no section is empty
    if hasTls && tls.len() == 0 { appendZeros(ref tls, 8); }
    var pdata = cfg.extra.pdata;
    let hasPdata = pdata.len() > 0;

    // Section RVAs.
    var res = cfg.resources;
    if res.manifest == "" && !cfg.efi { res.manifest = rsrc.manifest(cfg.gui); }
    var nsec = 5;
    if hasTls { nsec += 1; }
    if hasPdata { nsec += 1; }
    let headersSize = alignUp(DOS_HEADER_SIZE + 4 + COFF_SIZE + OPT_SIZE + nsec * SECT_HDR_SIZE, FILE_ALIGN);
    let textRVA = SECT_ALIGN;
    let rdataRVA = alignUp(textRVA + text.len(), SECT_ALIGN);
    var pdataRVA = 0;
    var dataRVA = alignUp(rdataRVA + maxi(rdata.len(), 1), SECT_ALIGN);
    if hasPdata {
        pdataRVA = dataRVA;
        dataRVA = alignUp(pdataRVA + pdata.len(), SECT_ALIGN);
    }
    var tlsRVA = 0;
    var rsrcRVA = alignUp(dataRVA + maxi(dataVirt, 1), SECT_ALIGN);
    if hasTls {
        tlsRVA = rsrcRVA;
        rsrcRVA = alignUp(tlsRVA + maxi(tls.len(), 1), SECT_ALIGN);
    }
    var rerr = "";
    let rs = rsrc.buildRsrc(res, rsrcRVA, ref rerr);
    if rerr != "" { panic(rerr); }
    let relocRVA = alignUp(rsrcRVA + rs.len(), SECT_ALIGN);
    let dataIdx = if hasPdata { 4 } else { 3 };
    let lay = Layout {
        textRVA: textRVA, rdataRVA: rdataRVA, pdataRVA: pdataRVA, dataRVA: dataRVA, tlsRVA: tlsRVA, dataIdx: dataIdx, tlsIdx: dataIdx + 1,
        relroOff: relroOff, dataOff: dataOff, bssOff: bssOff, stubLen: stubLen,
    };

    // Code relocations.
    for r in relocs {
        let P = textRVA + r.off;
        var S = 0;
        if !elf_arm64.isGOT(a64, r) {
            S = rvaOf(lay, p, defs, symOff, r.sym);
        } else {
            let li = localIdx.get(r.sym);
            if li >= 0 { S = dataRVA + localGOTOff + 8 * li; } else { S = dataRVA + iatSlot.get(r.sym); }
        }
        if a64 {
            // the image base is page aligned, so ADRP's pages hold as RVAs
            let e = elf_arm64.apply(ref text, r, P, S);
            if e != "" { panic("pe: {e}"); }
            continue;
        }
        let v = S + r.addend - P;
        if v < -2147483648 || v >= 2147483648 { panic("pe: relocation to {r.sym} out of range"); }
        put32(ref text, r.off, v);
    }

    // Absolute pointers: written for the preferred base, fixed up by the
    // loader through base relocations.
    var fixups = List<int>();
    i = 0;
    while i < localGOT.len() {
        let off = localGOTOff + 8 * i;
        put64(ref data, off, IMAGE_BASE + rvaOf(lay, p, defs, symOff, localGOT[i]));
        ref fixups.push(dataRVA + off);
        i += 1;
    }
    i = 0;
    while i < p.drSym.len() {
        var off = 0;
        let sec = p.drSection[i];
        if sec == elf.RELRO { off = relroOff + p.drOff[i]; }
        else if sec == elf.DATA { off = dataOff + p.drOff[i]; }
        else { panic("pe: data relocation in section {elf.sectionName(sec)}"); }
        put64(ref data, off, IMAGE_BASE + rvaOf(lay, p, defs, symOff, p.drSym[i]) + p.drAddend[i]);
        ref fixups.push(dataRVA + off);
        i += 1;
    }
    // PC-relative relocations in data (C switch tables)
    i = 0;
    while i < p.xrSym.len() {
        let sv = rvaOf(lay, p, defs, symOff, p.xrSym[i]);
        if sv < 0 { panic("pe: PC-relative data relocation to undefined symbol {p.xrSym[i]}"); }
        let at = secBase(lay, p.xrSection[i]) + p.xrOff[i];
        let v = sv + p.xrAddend[i] - at;
        let n = if p.xrKind[i] == elf.XR_PC64 { 8 } else { 4 };
        if n == 4 && (v < -2147483648 || v >= 2147483648) { panic("pe: PC-relative data relocation to {p.xrSym[i]} out of range"); }
        writeAt(ref text, ref rdata, ref pdata, ref data, ref tls, lay, p.xrSection[i], p.xrOff[i], v, n);
        i += 1;
    }
    // the C objects' other relocations
    let x = cfg.extra;
    i = 0;
    while i < x.rSym.len() {
        let sec = x.rSection[i];
        let sv = rvaOf(lay, p, defs, symOff, x.rSym[i]);
        if sv < 0 { panic("pe: relocation to undefined symbol {x.rSym[i]}"); }
        let at = secBase(lay, sec) + (if sec == elf.TEXT { stubLen } else { 0 }) + x.rOff[i];
        let k = x.rKind[i];
        if k == XK_ADDR64 {
            writeAt(ref text, ref rdata, ref pdata, ref data, ref tls, lay, sec, x.rOff[i], IMAGE_BASE + sv + x.rAddend[i], 8);
            ref fixups.push(at);
        } else if k == XK_ADDR32NB {
            writeAt(ref text, ref rdata, ref pdata, ref data, ref tls, lay, sec, x.rOff[i], sv + x.rAddend[i], 4);
        } else {
            let d = defs.get(x.rSym[i]);
            if d < 0 { panic("pe: section-relative relocation to {x.rSym[i]}"); }
            let ss = p.symSection[d];
            if k == XK_SECREL {
                writeAt(ref text, ref rdata, ref pdata, ref data, ref tls, lay, sec, x.rOff[i], sv + x.rAddend[i] - sectionRVA(lay, ss), 4);
            } else {
                writeAt(ref text, ref rdata, ref pdata, ref data, ref tls, lay, sec, x.rOff[i], sectionIndex(lay, ss), 2);
            }
        }
        i += 1;
    }
    // the exception directory's entries sorted by function
    if hasPdata { sortPdata(ref pdata, 0, pdata.len() / 12); }
    if hasTls {
        let idx = rvaOf(lay, p, defs, symOff, x.tlsIndex);
        if idx < 0 { panic("pe: no {x.tlsIndex} for the TLS directory"); }
        put64(ref data, tlsDirOff, IMAGE_BASE + tlsRVA);
        put64(ref data, tlsDirOff + 8, IMAGE_BASE + tlsRVA + tls.len());
        put64(ref data, tlsDirOff + 16, IMAGE_BASE + idx);
        put64(ref data, tlsDirOff + 24, IMAGE_BASE + dataRVA + tlsCbOff);
        var ch = 0;
        var al = 1;
        var lg = 1;
        while al < x.tlsAlign && lg < 14 {
            al *= 2;
            lg += 1;
        }
        if x.tlsAlign > 1 { ch = lg << 20; }
        put32(ref data, tlsDirOff + 36, ch);
        var k = 0;
        while k < 4 {
            ref fixups.push(dataRVA + tlsDirOff + 8 * k);
            k += 1;
        }
        k = 0;
        while k < x.tlsCallbacks.len() {
            let cb = rvaOf(lay, p, defs, symOff, x.tlsCallbacks[k]);
            if cb < 0 { panic("pe: TLS callback {x.tlsCallbacks[k]} is not defined"); }
            put64(ref data, tlsCbOff + 8 * k, IMAGE_BASE + cb);
            ref fixups.push(dataRVA + tlsCbOff + 8 * k);
            k += 1;
        }
    }

    // Import tables.
    i = 0;
    while i < dlls.len() {
        let e = importDirOff + 20 * i;
        put32(ref rdata, e, rdataRVA + iltOff[i]);
        put32(ref rdata, e + 12, rdataRVA + nameOff[i]);
        put32(ref rdata, e + 16, dataRVA + iatOff[i]);
        var j = 0;
        while j < funcs[i].len() {
            let h = rdataRVA + hintOff.get(funcs[i][j]);
            put64(ref rdata, iltOff[i] + 8 * j, h);
            put64(ref data, iatOff[i] + 8 * j, h);
            j += 1;
        }
        i += 1;
    }

    // Export directory.
    if exportDirOff >= 0 {
        let e = exportDirOff;
        put32(ref rdata, e + 12, rdataRVA + dllNameOff);
        put32(ref rdata, e + 16, 1);
        put32(ref rdata, e + 20, exports.len());
        put32(ref rdata, e + 24, exports.len());
        put32(ref rdata, e + 28, rdataRVA + eatOff);
        put32(ref rdata, e + 32, rdataRVA + enptOff);
        put32(ref rdata, e + 36, rdataRVA + eordOff);
        i = 0;
        while i < exports.len() {
            put32(ref rdata, eatOff + 4 * i, rvaOf(lay, p, defs, symOff, exports[i]));
            put32(ref rdata, enptOff + 4 * i, rdataRVA + exportNameOff[i]);
            put16(ref rdata, eordOff + 2 * i, i);
            i += 1;
        }
    }

    // Base relocations, one block per 4 KB page.
    var reloc = List<u8>();
    // sort the fixups (Go's sort.Slice: they are distinct)
    i = 1;
    while i < fixups.len() {
        let fx = fixups[i];
        var j = i;
        while j > 0 && fixups[j - 1] > fx {
            fixups[j] = fixups[j - 1];
            j -= 1;
        }
        fixups[j] = fx;
        i += 1;
    }
    i = 0;
    while i < fixups.len() {
        let page = fixups[i] & -4096;
        var j = i;
        while j < fixups.len() && (fixups[j] & -4096) == page { j += 1; }
        var n = j - i;
        if n % 2 == 1 { n += 1; }
        appendZeros(ref reloc, 8);
        put32(ref reloc, reloc.len() - 8, page);
        put32(ref reloc, reloc.len() - 4, 8 + 2 * n);
        var k = i;
        while k < j {
            appendZeros(ref reloc, 2);
            put16(ref reloc, reloc.len() - 2, (REL_BASED_DIR << 12) | (fixups[k] & 4095));
            k += 1;
        }
        if (j - i) % 2 == 1 { appendZeros(ref reloc, 2); }
        i = j;
    }
    if reloc.len() == 0 {
        // one no-op block: the image stays relocatable (ASLR) with nothing to fix
        appendZeros(ref reloc, 12);
        put32(ref reloc, 0, textRVA);
        put32(ref reloc, 4, 12);
    }

    // sections
    var sName = List<str>();
    var sRVA = List<int>();
    var sVirt = List<int>();
    var sBody = List<List<u8>>();
    var sFlags = List<int>();
    for s in [".text", ".rdata", ".data"] { ref sName.push(s); }
    for v in [textRVA, rdataRVA, dataRVA] { ref sRVA.push(v); }
    for v in [text.len(), rdata.len(), dataVirt] { ref sVirt.push(v); }
    ref sBody.push(text);
    ref sBody.push(rdata);
    ref sBody.push(data);
    for v in [SCN_CODE | SCN_EXEC | SCN_READ, SCN_INIT_DATA | SCN_READ, SCN_INIT_DATA | SCN_READ | SCN_WRITE] { ref sFlags.push(v); }
    if hasPdata {
        ref sName.insert(2, ".pdata");
        ref sRVA.insert(2, pdataRVA);
        ref sVirt.insert(2, pdata.len());
        ref sBody.insert(2, pdata);
        ref sFlags.insert(2, SCN_INIT_DATA | SCN_READ);
    }
    if hasTls {
        ref sName.push(".tls");
        ref sRVA.push(tlsRVA);
        ref sVirt.push(tls.len());
        ref sBody.push(tls);
        ref sFlags.push(SCN_INIT_DATA | SCN_READ | SCN_WRITE);
    }
    ref sName.push(".rsrc");
    ref sRVA.push(rsrcRVA);
    ref sVirt.push(rs.len());
    ref sBody.push(rs);
    ref sFlags.push(SCN_INIT_DATA | SCN_READ);
    ref sName.push(".reloc");
    ref sRVA.push(relocRVA);
    ref sVirt.push(reloc.len());
    ref sBody.push(reloc);
    ref sFlags.push(SCN_INIT_DATA | SCN_READ | SCN_DISCARD);
    var sFileOff = List<int>();
    var sRaw = List<int>();
    var off = headersSize;
    i = 0;
    while i < nsec {
        var fo = off;
        let raw = alignUp(sBody[i].len(), FILE_ALIGN);
        if raw == 0 { fo = 0; }
        ref sFileOff.push(fo);
        ref sRaw.push(raw);
        off += raw;
        if sVirt[i] == 0 { sVirt[i] = 1; }
        i += 1;
    }
    let sizeOfImage = alignUp(relocRVA + sVirt[nsec - 1], SECT_ALIGN);

    var out = List<u8>.withCapacity(off);
    appendZeros(ref out, off);
    // DOS header: just "MZ" and the offset of the PE header.
    out[0] = u8(77);
    out[1] = u8(90);
    put32(ref out, 60, DOS_HEADER_SIZE);
    let h = DOS_HEADER_SIZE;
    out[h] = u8(80);
    out[h + 1] = u8(69);
    let c = h + 4;
    // IMAGE_FILE_MACHINE_AMD64, or ARM64
    put16(ref out, c, if a64 { 43620 } else { 34404 });
    put16(ref out, c + 2, nsec);
    put16(ref out, c + 16, OPT_SIZE);
    // EXECUTABLE_IMAGE | LARGE_ADDRESS_AWARE, and DLL for a library
    put16(ref out, c + 18, if cfg.library { 34 | 8192 } else { 34 });
    let o = c + COFF_SIZE;
    put16(ref out, o, 523);
    out[o + 2] = u8(14);
    put32(ref out, o + 4, sRaw[0]);
    var initData = 0;
    i = 1;
    while i < nsec {
        initData += sRaw[i];
        i += 1;
    }
    put32(ref out, o + 8, initData);
    // a DLL's entry is DllMain itself, not the process entry stub
    put32(ref out, o + 16, if cfg.library { rvaOf(lay, p, defs, symOff, p.entry) } else { textRVA });
    put32(ref out, o + 20, textRVA);
    put64(ref out, o + 24, IMAGE_BASE);
    put32(ref out, o + 32, SECT_ALIGN);
    put32(ref out, o + 36, FILE_ALIGN);
    put16(ref out, o + 40, 6);
    put16(ref out, o + 48, 6);
    put32(ref out, o + 56, sizeOfImage);
    put32(ref out, o + 60, headersSize);
    var subsystem = 3;
    if cfg.gui { subsystem = 2; }
    if cfg.efi { subsystem = 10; }
    put16(ref out, o + 68, subsystem);
    // HIGH_ENTROPY_VA | DYNAMIC_BASE | NX_COMPAT, and TERMINAL_SERVER_AWARE
    // for an executable (not allowed on a DLL)
    put16(ref out, o + 70, if cfg.library { 32 | 64 | 256 } else { 32 | 64 | 256 | 32768 });
    put64(ref out, o + 72, STACK_RESERVE);
    put64(ref out, o + 80, STACK_COMMIT);
    put64(ref out, o + 88, HEAP_RESERVE);
    put64(ref out, o + 96, HEAP_COMMIT);
    put32(ref out, o + 108, NUM_DIRS);
    if exportDirOff >= 0 { dirEntry(ref out, o, DIR_EXPORT, rdataRVA + exportDirOff, exportSize); }
    if dlls.len() > 0 {
        dirEntry(ref out, o, DIR_IMPORT, rdataRVA + importDirOff, importDirSize);
        dirEntry(ref out, o, DIR_IAT, dataRVA, iatSize);
    }
    if hasPdata { dirEntry(ref out, o, DIR_EXCEPTION, pdataRVA, pdata.len()); }
    if hasTls { dirEntry(ref out, o, DIR_TLS, dataRVA + tlsDirOff, 40); }
    dirEntry(ref out, o, rsrc.DIR_RESOURCE, rsrcRVA, rs.len());
    dirEntry(ref out, o, DIR_BASE_RELOC, relocRVA, reloc.len());
    if debugDirOff >= 0 {
        dirEntry(ref out, o, DIR_DEBUG, rdataRVA + debugDirOff, 28);
        let e = debugDirOff;
        put32(ref sBody[1], e + 12, 2);
        put32(ref sBody[1], e + 16, rsdsLen);
        put32(ref sBody[1], e + 20, rdataRVA + rsdsOff);
        put32(ref sBody[1], e + 24, sFileOff[1] + rsdsOff);
    }
    let sh = o + OPT_SIZE;
    i = 0;
    while i < nsec {
        let e = sh + i * SECT_HDR_SIZE;
        var k = 0;
        while k < sName[i].len() {
            out[e + k] = sName[i].byteAt(k);
            k += 1;
        }
        put32(ref out, e + 8, sVirt[i]);
        put32(ref out, e + 12, sRVA[i]);
        put32(ref out, e + 16, sRaw[i]);
        put32(ref out, e + 20, sFileOff[i]);
        put32(ref out, e + 36, sFlags[i]);
        k = 0;
        while k < sBody[i].len() {
            out[sFileOff[i] + k] = sBody[i][k];
            k += 1;
        }
        i += 1;
    }
    var pdbOut = List<u8>();
    if p.hasDebug {
        var hdrs = List<u8>();
        i = 0;
        while i < nsec * SECT_HDR_SIZE {
            ref hdrs.push(out[sh + i]);
            i += 1;
        }
        let img = pdb.PDBImage { guid: guid, age: PDB_AGE, signature: 0, textSection: 1, textOffset: stubLen, textFlags: sFlags[0], sectionHeaders: hdrs };
        pdbOut = pdb.PDB(ref p.debug, img);
    }
    Linked { img: out, pdb: pdbOut }
}

fn dirEntry(ref List<u8> out, int o, int i, int rva, int size) {
    put32(ref out, o + 112 + 8 * i, rva);
    put32(ref out, o + 116 + 8 * i, size);
}

// secBase is the RVA of the start of a program section (text without the
// entry stub's offset: text symbols' offsets include it).
fn secBase(view Layout lay, int s) : int {
    if s == elf.TEXT { return lay.textRVA; }
    if s == elf.RODATA { return lay.rdataRVA; }
    if s == elf.RELRO { return lay.dataRVA + lay.relroOff; }
    if s == elf.DATA { return lay.dataRVA + lay.dataOff; }
    if s == TLS { return lay.tlsRVA; }
    if s == PDATA { return lay.pdataRVA; }
    lay.dataRVA + lay.bssOff
}

// sectionRVA is the RVA of the image section that program section s is
// in, and sectionIndex its 1-based number.
fn sectionRVA(view Layout lay, int s) : int {
    if s == elf.TEXT { return lay.textRVA; }
    if s == elf.RODATA { return lay.rdataRVA; }
    if s == TLS { return lay.tlsRVA; }
    if s == PDATA { return lay.pdataRVA; }
    lay.dataRVA
}

fn sectionIndex(view Layout lay, int s) : int {
    if s == elf.TEXT { return 1; }
    if s == elf.RODATA { return 2; }
    if s == PDATA { return 3; }
    if s == TLS { return lay.tlsIdx; }
    lay.dataIdx
}

// rvaOf is a symbol's RVA, or -1 when nothing defines it.
fn rvaOf(view Layout lay, view elf.Program p, view util.StrMap defs, view List<int> symOff, view str s) : int {
    if isImageBase(s) { return 0; }
    let d = defs.get(s);
    if d < 0 { return -1; }
    secBase(lay, p.symSection[d]) + symOff[d]
}

// writeAt writes the n-byte little-endian v at offset off of program
// section sec, as it is laid out in the image's section buffers.
fn writeAt(ref List<u8> text, ref List<u8> rdata, ref List<u8> pdata, ref List<u8> data, ref List<u8> tls, view Layout lay, int sec, int off, int v, int n) {
    if sec == elf.TEXT { putN(ref text, lay.stubLen + off, v, n); }
    else if sec == elf.RODATA { putN(ref rdata, off, v, n); }
    else if sec == PDATA { putN(ref pdata, off, v, n); }
    else if sec == elf.RELRO { putN(ref data, lay.relroOff + off, v, n); }
    else if sec == elf.DATA { putN(ref data, lay.dataOff + off, v, n); }
    else if sec == TLS { putN(ref tls, off, v, n); }
    else { panic("pe: relocation in zero-filled data"); }
}

fn putN(ref List<u8> b, int o, int v, int n) {
    if n == 8 { put64(ref b, o, v); } else if n == 4 { put32(ref b, o, v); } else { put16(ref b, o, v); }
}

// sortPdata sorts n RUNTIME_FUNCTION entries (12 bytes: begin, end and
// unwind RVAs) at off by their begin RVA, as the exception directory must
// be. They come mostly in order: an insertion sort of their indices.
fn sortPdata(ref List<u8> b, int off, int n) {
    var keys = List<int>.withCapacity(n);
    var idx = List<int>.withCapacity(n);
    var i = 0;
    while i < n {
        let e = off + 12 * i;
        ref keys.push(int(b[e]) | (int(b[e + 1]) << 8) | (int(b[e + 2]) << 16) | (int(b[e + 3]) << 24));
        ref idx.push(i);
        i += 1;
    }
    i = 1;
    var sorted = true;
    while i < n {
        let x = idx[i];
        var j = i;
        while j > 0 && keys[idx[j - 1]] > keys[x] {
            idx[j] = idx[j - 1];
            j -= 1;
            sorted = false;
        }
        idx[j] = x;
        i += 1;
    }
    if sorted { return; }
    var tmp = List<u8>.withCapacity(12 * n);
    for k in idx {
        var j = 0;
        while j < 12 {
            ref tmp.push(b[off + 12 * k + j]);
            j += 1;
        }
    }
    i = 0;
    while i < 12 * n {
        b[off + i] = tmp[i];
        i += 1;
    }
}
