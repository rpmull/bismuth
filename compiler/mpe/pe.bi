// pe: writes x86-64 Windows executables (PE32+) (a port of
// compiler/pe/pe.go). It is the Windows twin of melf, linking the same
// elf.Program: it lays out code and data, resolves code relocations,
// builds the import tables (the IAT is the GOT: imported functions are
// called through it), base relocations for absolute pointers (ASLR), and
// supplies the entry stub that calls main and then the C runtime's exit.
//
// Sections:
//
//	.text   entry stub, then code                       (RX)
//	.rdata  read-only data, import directory and names  (R)
//	.data   IAT, local GOT, relro data, data, then bss  (RW)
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
const DIR_IMPORT = 1;
const DIR_BASE_RELOC = 5;
const DIR_DEBUG = 6;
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

// startStub assembles the process entry: main(0, NULL), then
// exit(main's result).
fn startStub(str entry) : asm.Asm {
    var a = asm.newAsm();
    ref a.alu(insts.SUB, 8, x86.R(x86.RSP), x86.Imm(40));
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

// Config holds the image settings beyond the program itself.
struct Config {
    bool gui;
    rsrc.Resources resources;
    str pdbName;
}

fn newConfig() : Config { Config { gui: false, resources: rsrc.newResources(), pdbName: "" } }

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
}

// linkDebug produces the executable image and, when the program has debug
// information, its PDB (Go's LinkDebug). libNames/libLibs give each
// imported symbol's library as the frontend names it. Errors panic.
fn linkDebug(ref elf.Program p, view util.StrMap libIdx, view List<str> libLibs, view Config cfg) : Linked {
    if p.entry == "" { panic("pe: no entry function"); }
    let sa = startStub(p.entry);
    if sa.err != "" { panic(sa.err); }
    let stub = sa.buf;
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
        if r.kind != x86.REL_GOTPC32 {
            if defs.get(r.sym) < 0 { panic("pe: direct reference to undefined symbol {r.sym} (imports must go through the GOT)"); }
            continue;
        }
        if defs.get(r.sym) >= 0 {
            if localIdx.get(r.sym) < 0 {
                ref localIdx.put(r.sym, localGOT.len());
                ref localGOT.push(r.sym);
            }
            continue;
        }
        if p.importData.get(r.sym) >= 0 { panic("pe: imported data object {r.sym} is not supported on Windows"); }
        if imported.get(r.sym) >= 0 { continue; }
        ref imported.put(r.sym, 1);
        let li = libIdx.get(r.sym);
        var lib = "";
        if li >= 0 { lib = libLibs[li]; }
        let name = dllName(lib);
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
        if defs.get(s) < 0 { panic("pe: data pointer to imported symbol {s} is not supported on Windows"); }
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

    // .data: IAT, local GOT, relro, data; bss after the file bytes.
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
    let bssOff = alignUp(data.len(), maxi(p.bssAlign, 1));
    let dataVirt = bssOff + p.bssSize;

    // Section RVAs.
    var res = cfg.resources;
    if res.manifest == "" { res.manifest = rsrc.manifest(cfg.gui); }
    let nsec = 5;
    let headersSize = alignUp(DOS_HEADER_SIZE + 4 + COFF_SIZE + OPT_SIZE + nsec * SECT_HDR_SIZE, FILE_ALIGN);
    let textRVA = SECT_ALIGN;
    let rdataRVA = alignUp(textRVA + text.len(), SECT_ALIGN);
    let dataRVA = alignUp(rdataRVA + maxi(rdata.len(), 1), SECT_ALIGN);
    let rsrcRVA = alignUp(dataRVA + maxi(dataVirt, 1), SECT_ALIGN);
    var rerr = "";
    let rs = rsrc.buildRsrc(res, rsrcRVA, ref rerr);
    if rerr != "" { panic(rerr); }
    let relocRVA = alignUp(rsrcRVA + rs.len(), SECT_ALIGN);

    // Code relocations.
    for r in relocs {
        let P = textRVA + r.off;
        var S = 0;
        if r.kind == x86.REL_PC32 {
            let d = defs.get(r.sym);
            S = secBase(p.symSection[d], textRVA, rdataRVA, dataRVA, relroOff, dataOff, bssOff) + symOff[d];
        } else {
            let li = localIdx.get(r.sym);
            if li >= 0 { S = dataRVA + localGOTOff + 8 * li; } else { S = dataRVA + iatSlot.get(r.sym); }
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
        let d = defs.get(localGOT[i]);
        put64(ref data, off, IMAGE_BASE + secBase(p.symSection[d], textRVA, rdataRVA, dataRVA, relroOff, dataOff, bssOff) + symOff[d]);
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
        let d = defs.get(p.drSym[i]);
        put64(ref data, off, IMAGE_BASE + secBase(p.symSection[d], textRVA, rdataRVA, dataRVA, relroOff, dataOff, bssOff) + symOff[d] + p.drAddend[i]);
        ref fixups.push(dataRVA + off);
        i += 1;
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

    // Base relocations, one block per 4 KB page.
    var reloc = List<u8>();
    // sort the fixups (Go's sort.Slice: they are distinct)
    i = 1;
    while i < fixups.len() {
        let x = fixups[i];
        var j = i;
        while j > 0 && fixups[j - 1] > x {
            fixups[j] = fixups[j - 1];
            j -= 1;
        }
        fixups[j] = x;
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
    var sName = [".text", ".rdata", ".data", ".rsrc", ".reloc"];
    var sRVA = List<int>();
    var sVirt = List<int>();
    var sBody = List<List<u8>>();
    var sFlags = List<int>();
    for x in [textRVA, rdataRVA, dataRVA, rsrcRVA, relocRVA] { ref sRVA.push(x); }
    for x in [text.len(), rdata.len(), dataVirt, rs.len(), reloc.len()] { ref sVirt.push(x); }
    ref sBody.push(text);
    ref sBody.push(rdata);
    ref sBody.push(data);
    ref sBody.push(rs);
    ref sBody.push(reloc);
    for x in [SCN_CODE | SCN_EXEC | SCN_READ, SCN_INIT_DATA | SCN_READ, SCN_INIT_DATA | SCN_READ | SCN_WRITE, SCN_INIT_DATA | SCN_READ, SCN_INIT_DATA | SCN_READ | SCN_DISCARD] { ref sFlags.push(x); }
    var sFileOff = List<int>();
    var sRaw = List<int>();
    var off = headersSize;
    i = 0;
    while i < 5 {
        var fo = off;
        let raw = alignUp(sBody[i].len(), FILE_ALIGN);
        if raw == 0 { fo = 0; }
        ref sFileOff.push(fo);
        ref sRaw.push(raw);
        off += raw;
        if sVirt[i] == 0 { sVirt[i] = 1; }
        i += 1;
    }
    let sizeOfImage = alignUp(relocRVA + sVirt[4], SECT_ALIGN);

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
    put16(ref out, c, 34404);
    put16(ref out, c + 2, nsec);
    put16(ref out, c + 16, OPT_SIZE);
    put16(ref out, c + 18, 34);
    let o = c + COFF_SIZE;
    put16(ref out, o, 523);
    out[o + 2] = u8(14);
    put32(ref out, o + 4, sRaw[0]);
    var initData = 0;
    i = 1;
    while i < 5 {
        initData += sRaw[i];
        i += 1;
    }
    put32(ref out, o + 8, initData);
    put32(ref out, o + 16, textRVA);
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
    put16(ref out, o + 68, subsystem);
    put16(ref out, o + 70, 32 | 64 | 256 | 32768);
    put64(ref out, o + 72, STACK_RESERVE);
    put64(ref out, o + 80, STACK_COMMIT);
    put64(ref out, o + 88, HEAP_RESERVE);
    put64(ref out, o + 96, HEAP_COMMIT);
    put32(ref out, o + 108, NUM_DIRS);
    if dlls.len() > 0 {
        dirEntry(ref out, o, DIR_IMPORT, rdataRVA + importDirOff, importDirSize);
        dirEntry(ref out, o, DIR_IAT, dataRVA, iatSize);
    }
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
    while i < 5 {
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
        while i < 5 * SECT_HDR_SIZE {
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

fn secBase(int s, int textRVA, int rdataRVA, int dataRVA, int relroOff, int dataOff, int bssOff) : int {
    if s == elf.TEXT { return textRVA; }
    if s == elf.RODATA { return rdataRVA; }
    if s == elf.RELRO { return dataRVA + relroOff; }
    if s == elf.DATA { return dataRVA + dataOff; }
    dataRVA + bssOff
}
