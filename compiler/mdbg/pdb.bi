// pdb: CodeView debug information in a PDB 7.0 file (a port of
// compiler/dbg/pdb.go), the format Visual Studio, WinDbg and RemedyBG read
// for Windows executables. The executable names the PDB (and its GUID and
// age) in a CodeView debug directory entry, which mpe writes.
//
// The PDB is an MSF container (a little file system of 4 KB blocks) of
// streams: PDB info, TPI (types), DBI (modules, sections, files), IPI,
// /names, the module's CodeView symbols and C13 line tables, the public
// symbols and the globals and publics hash streams.

import util;
import std.crypto;
import mir.ir;
import mir.eval;
import mdbg.dbg;
import mdbg.dwarf;

// PDBImage is what the PDB needs to know of the executable.
struct PDBImage {
    List<u8> guid;
    int age;
    int signature;
    int textSection;
    int textOffset;
    int textFlags;
    List<u8> sectionHeaders;
}

// pdbGUID derives a GUID for a build from bytes that identify it.
fn pdbGUID(view List<u8> parts) : List<u8> {
    let h = crypto.sha256(parts);
    var g = List<u8>();
    var i = 0;
    while i < 16 {
        ref g.push(h[i]);
        i += 1;
    }
    g[7] = u8((int(g[7]) & 15) | 80);
    g[8] = u8((int(g[8]) & 63) | 128);
    g
}

const MSF_BLOCK = 4096;
const CV_SIGNATURE = 4;
const INVALID_INDEX = 65535;

const S_OBJNAME = 4353;
const S_COMPILE3 = 4412;
const S_GPROC32 = 4368;
const S_LPROC32 = 4367;
const S_FRAMEPROC = 4114;
const S_REGREL32 = 4369;
const S_LOCAL = 4414;
const S_END = 6;
const S_PUB32 = 4366;
const DEBUG_S_LINES = 242;
const DEBUG_S_CHKSUMS = 244;

const LF_POINTER = 4098;
const LF_FIELDLIST = 4611;
const LF_ARRAY = 5379;
const LF_STRUCTURE = 5381;
const LF_MEMBER = 5389;
const LF_ULONG = 32772;
const LF_UQUAD = 32778;

const T_VOID = 3;
const T_64PVOID = 1539;
const T_BOOL08 = 48;
const T_REAL32 = 64;
const T_REAL64 = 65;
const T_CHAR32 = 123;
const T_UINT8 = 119;

// cvReg maps the backend's x86-64 register numbers to CodeView's; -1 if
// there is none.
fn cvReg(int r) : int {
    if r < 16 {
        let m = [328, 330, 331, 329, 335, 334, 332, 333, 336, 337, 338, 339, 340, 341, 342, 343];
        return m[r];
    }
    if r < 32 { return 154 + r - 16; }
    -1
}

fn zeros(int n) : List<u8> {
    var b = List<u8>.withCapacity(n);
    var i = 0;
    while i < n {
        ref b.push(u8(0));
        i += 1;
    }
    b
}

// Msf is the list of streams of an MSF file.
struct Msf {
    List<List<u8>> streams;
}

impl Msf {
    fn add(ref self) : int {
        ref self.streams.push(List<u8>());
        self.streams.len() - 1
    }
}

// symbol adds a CodeView symbol record and returns its offset.
fn symbol(ref dwarf.Buf syms, int kind, view List<u8> body) : int {
    let at = syms.b.len();
    let n = 2 + body.len();
    let pd = (4 - (2 + n) % 4) % 4;
    ref syms.u16(n + pd);
    ref syms.u16(kind);
    ref syms.bytes(body);
    var i = 0;
    while i < pd {
        ref syms.u8(0);
        i += 1;
    }
    at
}

// PDB returns a PDB file for an x86-64 executable.
fn PDB(ref dbg.Info info, view PDBImage img) : List<u8> {
    var m = Msf { streams: List<List<u8>>() };
    ref m.add();
    let infoIdx = ref m.add();
    let tpiIdx = ref m.add();
    let dbiIdx = ref m.add();
    let ipiIdx = ref m.add();
    let namesIdx = ref m.add();
    let tpiHashIdx = ref m.add();
    let modIdx = ref m.add();
    let sectIdx = ref m.add();
    let symIdx = ref m.add();
    let globIdx = ref m.add();
    let pubIdx = ref m.add();

    var names = newStrTab();
    var types = newTpi();

    // The module: symbols, then line tables.
    var files = List<str>();
    for f in info.files { ref files.push(winPath(info.compDir, f)); }
    var chk = dwarf.newBuf();
    var chkOff = List<int>();
    for f in files {
        ref chkOff.push(chk.b.len());
        ref chk.u32(ref names.add(f));
        ref chk.u16(0);
        ref chk.u16(0);
    }
    var syms = dwarf.newBuf();
    ref syms.u32(CV_SIGNATURE);
    var b = dwarf.newBuf();
    ref b.u32(0);
    ref b.str(info.name);
    symbol(ref syms, S_OBJNAME, b.b);
    b = dwarf.newBuf();
    ref b.u32(0);
    ref b.u16(208);
    ref b.bytes(zeros(16));
    ref b.str(info.producer);
    symbol(ref syms, S_COMPILE3, b.b);

    var lines = dwarf.newBuf();
    var pubName = List<str>();
    var pubOff = List<int>();
    var fi = 0;
    while fi < info.funcs.len() {
        let f = info.funcs[fi];
        fi += 1;
        let off = (img.textOffset + f.lo) & 4294967295;
        let size = (f.hi - f.lo) & 4294967295;
        ref pubName.push(f.name);
        ref pubOff.push(off);
        b = dwarf.newBuf();
        ref b.u32(0);
        ref b.u32(0);
        ref b.u32(0);
        ref b.u32(size);
        ref b.u32(0);
        ref b.u32(size);
        ref b.u32(0);
        ref b.u32(off);
        ref b.u16(img.textSection);
        ref b.u8(0);
        ref b.str(f.name);
        var kind = S_GPROC32;
        if !f.external { kind = S_LPROC32; }
        let proc = symbol(ref syms, kind, b.b);
        b = dwarf.newBuf();
        ref b.u32(f.frameSize);
        ref b.u32(0);
        ref b.u32(0);
        ref b.u32(0);
        ref b.u32(0);
        ref b.u16(0);
        ref b.u32(16384 | 65536);
        symbol(ref syms, S_FRAMEPROC, b.b);
        for v in f.vars {
            let t = tpiTyp(ref types, ref info.types, v.typ);
            if v.locs.len() == 1 && v.locs[0].lo == 0 && v.locs[0].hi == 0 && v.locs[0].kind == dbg.LOC_MEM && cvReg(v.locs[0].reg) > 0 {
                let l = v.locs[0];
                b = dwarf.newBuf();
                ref b.u32(l.off);
                ref b.u32(t);
                ref b.u16(cvReg(l.reg));
                ref b.str(v.name);
                symbol(ref syms, S_REGREL32, b.b);
                continue;
            }
            var rKind = List<int>();
            var rBody = List<List<u8>>();
            for l in v.locs {
                let r = cvReg(l.reg);
                if r < 0 || (l.kind != dbg.LOC_REG && l.kind != dbg.LOC_MEM) { continue; }
                var lo = l.lo;
                while eval.ult(lo, l.hi) {
                    var n = l.hi - lo;
                    if eval.ugt(n, 65535) { n = 65535; }
                    var rb = dwarf.newBuf();
                    ref rb.u16(r);
                    if l.kind == dbg.LOC_MEM {
                        ref rb.u16(0);
                        ref rb.u32(l.off);
                    } else {
                        ref rb.u16(0);
                    }
                    ref rb.u32(img.textOffset + lo);
                    ref rb.u16(img.textSection);
                    ref rb.u16(n);
                    if l.kind == dbg.LOC_MEM { ref rKind.push(4421); } else { ref rKind.push(4417); }
                    ref rBody.push(rb.b);
                    lo += 65535;
                }
            }
            b = dwarf.newBuf();
            ref b.u32(t);
            var flags = 0;
            if v.param > 0 { flags |= 1; }
            if rKind.len() == 0 { flags |= 256; }
            ref b.u16(flags);
            ref b.str(v.name);
            symbol(ref syms, S_LOCAL, b.b);
            var k = 0;
            while k < rKind.len() {
                symbol(ref syms, rKind[k], rBody[k]);
                k += 1;
            }
        }
        let end = symbol(ref syms, S_END, List<u8>());
        ref syms.put32(proc + 8, end);

        // DEBUG_S_LINES: blocks of rows by file
        var body = dwarf.newBuf();
        ref body.u32(off);
        ref body.u16(img.textSection);
        ref body.u16(0);
        ref body.u32(size);
        var j = 0;
        while j < f.lAddr.len() {
            let file = f.lFile[j];
            var k = j;
            var entries = dwarf.newBuf();
            var n = 0;
            while k < f.lAddr.len() && f.lFile[k] == file {
                let line = f.lLine[k];
                let addr = f.lAddr[k];
                k += 1;
                if line <= 0 || line > 16777215 || eval.ult(addr, f.lo) || eval.uge(addr, f.hi) { continue; }
                ref entries.u32(addr - f.lo);
                ref entries.u32(line | 2147483648);
                n += 1;
            }
            if n > 0 && file > 0 && file <= chkOff.len() {
                ref body.u32(chkOff[file - 1]);
                ref body.u32(n);
                ref body.u32(12 + entries.b.len());
                ref body.bytes(entries.b);
            }
            j = k;
        }
        subsection(ref lines, DEBUG_S_LINES, body.b);
    }
    subsection(ref lines, DEBUG_S_CHKSUMS, chk.b);
    var mod = dwarf.newBuf();
    ref mod.bytes(syms.b);
    ref mod.bytes(lines.b);
    ref mod.u32(0);
    m.streams[modIdx] = mod.b;

    // Public symbols, indexed by the publics stream; no globals.
    var order = List<int>();
    var i = 0;
    while i < pubOff.len() {
        var j = order.len();
        ref order.push(i);
        while j > 0 && eval.ult(pubOff[i], pubOff[order[j - 1]]) {
            order[j] = order[j - 1];
            j -= 1;
        }
        order[j] = i;
        i += 1;
    }
    var symRec = dwarf.newBuf();
    var gName = List<str>();
    var gOff = List<int>();
    var addrMap = dwarf.newBuf();
    for pi in order {
        let at = symRec.b.len();
        b = dwarf.newBuf();
        ref b.u32(2);
        ref b.u32(pubOff[pi]);
        ref b.u16(img.textSection);
        ref b.str(pubName[pi]);
        let n = 2 + b.b.len();
        let pd = (4 - (2 + n) % 4) % 4;
        ref symRec.u16(n + pd);
        ref symRec.u16(S_PUB32);
        ref symRec.bytes(b.b);
        ref symRec.bytes(zeros(pd));
        ref gName.push(pubName[pi]);
        ref gOff.push(at);
        ref addrMap.u32(at);
    }
    m.streams[symIdx] = symRec.b;
    m.streams[globIdx] = gsiHash(List<str>(), List<int>());
    let pubHash = gsiHash(gName, gOff);
    var ps = dwarf.newBuf();
    ref ps.u32(pubHash.len());
    ref ps.u32(addrMap.b.len());
    ref ps.u32(0);
    ref ps.u32(0);
    ref ps.u16(0);
    ref ps.u16(0);
    ref ps.u32(0);
    ref ps.u32(0);
    ref ps.bytes(pubHash);
    ref ps.bytes(addrMap.b);
    m.streams[pubIdx] = ps.b;

    // Types.
    var hash = List<u8>();
    let tpi = tpiStreams(ref types, ref info.types, tpiHashIdx, ref hash);
    m.streams[tpiIdx] = tpi;
    m.streams[tpiHashIdx] = hash;
    var empty = newTpi();
    var h2 = List<u8>();
    m.streams[ipiIdx] = tpiStreams(ref empty, ref info.types, INVALID_INDEX, ref h2);
    m.streams[namesIdx] = names.bytes();
    m.streams[sectIdx] = img.sectionHeaders;

    // DBI.
    var modi = dwarf.newBuf();
    ref modi.u32(0);
    contrib(ref modi, img, info.codeSize);
    ref modi.u16(0);
    ref modi.u16(modIdx);
    ref modi.u32(syms.b.len());
    ref modi.u32(0);
    ref modi.u32(lines.b.len());
    ref modi.u16(files.len());
    ref modi.u16(0);
    ref modi.u32(0);
    ref modi.u32(0);
    ref modi.u32(0);
    ref modi.str(info.name);
    ref modi.str(info.name);
    align4(ref modi);
    var secContrib = dwarf.newBuf();
    ref secContrib.u32(4026400768 + 19970605);
    contrib(ref secContrib, img, info.codeSize);
    let nsect = img.sectionHeaders.len() / 40;
    var secMap = dwarf.newBuf();
    ref secMap.u16(nsect + 1);
    ref secMap.u16(nsect + 1);
    i = 0;
    while i < nsect {
        let h = 40 * i;
        let ch = rd32(img.sectionHeaders, h + 36);
        var fl = 8 | 256;
        if ch & 1073741824 != 0 { fl |= 1; }
        if ch & 2147483648 != 0 { fl |= 2; }
        if ch & 536870912 != 0 { fl |= 4; }
        ref secMap.u16(fl);
        ref secMap.u16(0);
        ref secMap.u16(0);
        ref secMap.u16(i + 1);
        ref secMap.u16(65535);
        ref secMap.u16(65535);
        ref secMap.u32(0);
        ref secMap.u32(rd32(img.sectionHeaders, h + 8));
        i += 1;
    }
    ref secMap.u16(512 | 8);
    ref secMap.u16(0);
    ref secMap.u16(0);
    ref secMap.u16(nsect + 1);
    ref secMap.u16(65535);
    ref secMap.u16(65535);
    ref secMap.u32(0);
    ref secMap.u32(4294967295);
    var fileInfo = dwarf.newBuf();
    ref fileInfo.u16(1);
    ref fileInfo.u16(files.len());
    ref fileInfo.u16(0);
    ref fileInfo.u16(files.len());
    var fnames = dwarf.newBuf();
    for f in files {
        ref fileInfo.u32(fnames.b.len());
        ref fnames.str(f);
    }
    ref fileInfo.bytes(fnames.b);
    align4(ref fileInfo);
    var dbgHdr = dwarf.newBuf();
    i = 0;
    while i < 11 {
        if i == 5 { ref dbgHdr.u16(sectIdx); } else { ref dbgHdr.u16(INVALID_INDEX); }
        i += 1;
    }
    var dbi = dwarf.newBuf();
    ref dbi.u32(4294967295);
    ref dbi.u32(19990903);
    ref dbi.u32(img.age);
    ref dbi.u16(globIdx);
    ref dbi.u16(32768 | (14 << 8) | 11);
    ref dbi.u16(pubIdx);
    ref dbi.u16(0);
    ref dbi.u16(symIdx);
    ref dbi.u16(0);
    ref dbi.u32(modi.b.len());
    ref dbi.u32(secContrib.b.len());
    ref dbi.u32(secMap.b.len());
    ref dbi.u32(fileInfo.b.len());
    ref dbi.u32(0);
    ref dbi.u32(0);
    ref dbi.u32(dbgHdr.b.len());
    var ecTab = newStrTab();
    let ec = ecTab.bytes();
    ref dbi.u32(ec.len());
    ref dbi.u16(0);
    ref dbi.u16(34404);
    ref dbi.u32(0);
    ref dbi.bytes(modi.b);
    ref dbi.bytes(secContrib.b);
    ref dbi.bytes(secMap.b);
    ref dbi.bytes(fileInfo.b);
    ref dbi.bytes(ec);
    ref dbi.bytes(dbgHdr.b);
    m.streams[dbiIdx] = dbi.b;

    // PDB info.
    var is = dwarf.newBuf();
    ref is.u32(20000404);
    ref is.u32(img.signature);
    ref is.u32(img.age);
    ref is.bytes(img.guid);
    ref is.u32(7);
    ref is.str("/names");
    ref is.u32(1);
    ref is.u32(1);
    ref is.u32(1);
    ref is.u32(1);
    ref is.u32(0);
    ref is.u32(0);
    ref is.u32(namesIdx);
    ref is.u32(20140508);
    m.streams[infoIdx] = is.b;
    msfBytes(m)
}

fn rd32(view List<u8> b, int o) : int { int(b[o]) | (int(b[o + 1]) << 8) | (int(b[o + 2]) << 16) | (int(b[o + 3]) << 24) }

fn contrib(ref dwarf.Buf b, view PDBImage img, int codeSize) {
    ref b.u16(img.textSection);
    ref b.u16(0);
    ref b.u32(img.textOffset);
    ref b.u32(codeSize);
    ref b.u32(img.textFlags);
    ref b.u16(0);
    ref b.u16(0);
    ref b.u32(0);
    ref b.u32(0);
}

fn subsection(ref dwarf.Buf b, int kind, view List<u8> body) {
    ref b.u32(kind);
    ref b.u32(body.len());
    ref b.bytes(body);
    align4(ref b);
}

fn align4(ref dwarf.Buf b) {
    while b.b.len() % 4 != 0 { ref b.u8(0); }
}

// winPath names a source file as the PDB records it: absolute, joined to
// the build directory when relative.
fn winPath(view str dir, view str f) : str {
    if (f.len() > 0 && f.byteAt(0) == 47) || (f.len() > 2 && f.byteAt(1) == 58) || dir == "" { return f; }
    var bs = false;
    var i = 0;
    while i < dir.len() {
        if dir.byteAt(i) == 92 { bs = true; }
        i += 1;
    }
    if bs {
        var sb = StrBuf.new();
        ref sb.write(dir);
        ref sb.write("\\");
        i = 0;
        while i < f.len() {
            let c = f.byteAt(i);
            if c == 47 { ref sb.writeByte(u8(92)); } else { ref sb.writeByte(c); }
            i += 1;
        }
        return sb.str();
    }
    cleanPath("{dir}/{f}")
}

// cleanPath is Go's path.Clean.
fn cleanPath(view str p) : str {
    if p == "" { return "."; }
    let rooted = p.byteAt(0) == 47;
    var parts = List<str>();
    var st = 0;
    var i = 0;
    while i <= p.len() {
        if i == p.len() || p.byteAt(i) == 47 {
            let el = p.sub(st, i);
            if el == "" || el == "." {
            } else if el == ".." {
                if parts.len() > 0 && parts[parts.len() - 1] != ".." {
                    ref parts.pop();
                } else if !rooted {
                    ref parts.push("..");
                }
            } else {
                ref parts.push(el);
            }
            st = i + 1;
        }
        i += 1;
    }
    var sb = StrBuf.new();
    if rooted { ref sb.write("/"); }
    i = 0;
    while i < parts.len() {
        if i > 0 { ref sb.write("/"); }
        ref sb.write(parts[i]);
        i += 1;
    }
    let s = sb.str();
    if s == "" { return "."; }
    s
}

// hashStringV1 is the PDB's string hash (LLVM's hashStringV1).
fn hashStringV1(view str s) : int {
    var r = 0;
    let n = s.len();
    var i = 0;
    while i + 4 <= n {
        r = r ^ (int(s.byteAt(i)) | (int(s.byteAt(i + 1)) << 8) | (int(s.byteAt(i + 2)) << 16) | (int(s.byteAt(i + 3)) << 24));
        i += 4;
    }
    if n - i >= 2 {
        r = r ^ (int(s.byteAt(i)) | (int(s.byteAt(i + 1)) << 8));
        i += 2;
    }
    if n - i == 1 { r = r ^ int(s.byteAt(i)); }
    r = r | 538976288;
    r = r ^ (r >> 11);
    r ^ (r >> 16)
}

// jamCRC is CRC-32 without the final inversion, from 0 (LLVM's JamCRC):
// ^crc32.Update(0xffffffff, IEEE, b).
fn jamCRC(view List<u8> b) : int {
    // Go's Update inverts on entry and exit: entry ^0xffffffff gives 0
    var crc = 0;
    for x in b {
        crc = crc ^ int(x);
        var k = 0;
        while k < 8 {
            if crc & 1 != 0 { crc = (crc >> 1) ^ 3988292384; } else { crc = crc >> 1; }
            k += 1;
        }
    }
    // Update's result is ^crc; the jamCRC inverts it back
    crc & 4294967295
}

// StrTab is a PDB string table (/names).
struct StrTab {
    List<u8> buf;
    util.StrMap offs;
    List<str> list;
}

fn newStrTab() : StrTab {
    var t = StrTab { buf: List<u8>(), offs: util.StrMap.new(), list: List<str>() };
    ref t.buf.push(u8(0));
    ref t.offs.put("", 0);
    t
}

impl StrTab {
    fn add(ref self, view str s) : int {
        let o = self.offs.get(s);
        if o >= 0 { return o; }
        let n = self.buf.len();
        var i = 0;
        while i < s.len() {
            ref self.buf.push(s.byteAt(i));
            i += 1;
        }
        ref self.buf.push(u8(0));
        ref self.offs.put(s, n);
        ref self.list.push(s);
        n
    }

    fn bytes(view self) : List<u8> {
        var b = dwarf.newBuf();
        ref b.u32(4026462206);
        ref b.u32(1);
        ref b.u32(self.buf.len());
        ref b.bytes(self.buf);
        let nb = self.list.len() * 2 + 1;
        var buckets = util.ints(nb, 0);
        for s in self.list {
            var i = hashStringV1(s) % nb;
            while buckets[i] != 0 { i = (i + 1) % nb; }
            buckets[i] = self.offs.get(s);
        }
        ref b.u32(nb);
        for x in buckets { ref b.u32(x); }
        ref b.u32(self.list.len());
        b.b
    }
}

const GSI_BUCKETS = 4096;

fn lowerStr(view str s) : str {
    var sb = StrBuf.new();
    var i = 0;
    while i < s.len() {
        let c = int(s.byteAt(i));
        if c >= 65 && c <= 90 { ref sb.writeByte(u8(c + 32)); } else { ref sb.writeByte(u8(c)); }
        i += 1;
    }
    sb.str()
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

fn gsiLess(view List<int> bucket, view List<str> name, int i, int j) : bool {
    if bucket[i] != bucket[j] { return bucket[i] < bucket[j]; }
    let a = name[i];
    let b = name[j];
    if a.len() != b.len() { return a.len() < b.len(); }
    strLess(lowerStr(a), lowerStr(b))
}

// gsiHash is a GSI hash table (the globals and publics streams).
fn gsiHash(view List<str> name, view List<int> off) : List<u8> {
    var bucket = List<int>();
    for n in name { ref bucket.push(hashStringV1(n) % GSI_BUCKETS); }
    var order = List<int>();
    var i = 0;
    while i < name.len() {
        var j = order.len();
        ref order.push(i);
        while j > 0 && gsiLess(bucket, name, i, order[j - 1]) {
            order[j] = order[j - 1];
            j -= 1;
        }
        order[j] = i;
        i += 1;
    }
    var records = dwarf.newBuf();
    var bitmap = dwarf.newBuf();
    var buckets = dwarf.newBuf();
    var words = util.ints((GSI_BUCKETS + 32) / 32, 0);
    i = 0;
    while i < order.len() {
        let h = order[i];
        ref records.u32(off[h] + 1);
        ref records.u32(1);
        if i == 0 || bucket[order[i - 1]] != bucket[h] {
            words[bucket[h] / 32] = words[bucket[h] / 32] | (1 << (bucket[h] % 32));
            ref buckets.u32(i * 12);
        }
        i += 1;
    }
    for w in words { ref bitmap.u32(w); }
    var b = dwarf.newBuf();
    ref b.u32(4294967295);
    ref b.u32(4026400768 + 19990810);
    ref b.u32(records.b.len());
    ref b.u32(bitmap.b.len() + buckets.b.len());
    ref b.bytes(records.b);
    ref b.bytes(bitmap.b);
    ref b.bytes(buckets.b);
    b.b
}

// Tpi collects type records (Go's tpiBuilder); idx and fwd map type ids.
struct Tpi {
    List<List<u8>> recs;
    List<int> hashes;
    util.IntMap idx;
    util.IntMap fwd;
    List<int> fwds;
}

fn newTpi() : Tpi { Tpi { recs: List<List<u8>>(), hashes: List<int>(), idx: util.IntMap.new(), fwd: util.IntMap.new(), fwds: List<int>() } }

fn tpiAdd(ref Tpi t, int kind, view List<u8> body, int hash0, bool udt) : int {
    let n = 2 + body.len();
    let pd = (4 - (2 + n) % 4) % 4;
    var r = dwarf.newBuf();
    ref r.u16(n + pd);
    ref r.u16(kind);
    ref r.bytes(body);
    var i = pd;
    while i > 0 {
        ref r.u8(240 + i);
        i -= 1;
    }
    var hash = hash0;
    if !udt { hash = jamCRC(r.b); }
    ref t.recs.push(r.b);
    ref t.hashes.push(hash);
    4096 + t.recs.len() - 1
}

fn numeric(ref dwarf.Buf b, int x) {
    if eval.ult(x, 32768) {
        ref b.u16(x);
    } else if eval.ule(x, 4294967295) {
        ref b.u16(LF_ULONG);
        ref b.u32(x);
    } else {
        ref b.u16(LF_UQUAD);
        ref b.u64(x);
    }
}

fn tpiTyp(ref Tpi t, ref ir.DbgTypes ts, int d) : int {
    if d < 0 { return T_VOID; }
    let have = t.idx.get(d);
    if have >= 0 { return have; }
    var i = 0;
    let k = ts.kind[d];
    if k == ir.DBG_SIGNED || k == ir.DBG_UNSIGNED {
        let sz = ts.size[d];
        var base = 0;
        if sz == 1 { base = 104; } else if sz == 2 { base = 114; } else if sz == 4 { base = 116; } else if sz == 8 { base = 118; }
        if base == 0 { base = 118; }
        if k == ir.DBG_UNSIGNED { base += 1; }
        i = base;
    } else if k == ir.DBG_BOOL {
        i = T_BOOL08;
    } else if k == ir.DBG_CHAR {
        i = T_CHAR32;
    } else if k == ir.DBG_FLOAT {
        i = T_REAL32;
        if ts.size[d] == 8 { i = T_REAL64; }
    } else if k == ir.DBG_POINTER {
        let e = ts.elem[d];
        if e < 0 {
            i = T_64PVOID;
        } else {
            var rf = 0;
            if ts.kind[e] == ir.DBG_STRUCT { rf = fwdRef(ref t, ref ts, e); } else { rf = tpiTyp(ref t, ref ts, e); }
            if rf < 4096 && (rf & 65280) == 0 {
                i = 1536 | rf;
            } else {
                var b = dwarf.newBuf();
                ref b.u32(rf);
                ref b.u32(12 | (8 << 13));
                i = tpiAdd(ref t, LF_POINTER, b.b, 0, false);
            }
        }
    } else if k == ir.DBG_ARRAY {
        let elem = tpiTyp(ref t, ref ts, ts.elem[d]);
        var b = dwarf.newBuf();
        ref b.u32(elem);
        ref b.u32(T_UINT8);
        numeric(ref b, ts.size[d]);
        ref b.str("");
        i = tpiAdd(ref t, LF_ARRAY, b.b, 0, false);
    } else {
        var fl = dwarf.newBuf();
        var j = 0;
        let nf = ts.fName[d].len();
        while j < nf {
            let ft = tpiTyp(ref t, ref ts, ts.fType[d][j]);
            ref fl.u16(LF_MEMBER);
            ref fl.u16(3);
            ref fl.u32(ft);
            numeric(ref fl, ts.fOff[d][j]);
            ref fl.str(ts.fName[d][j]);
            var p = (4 - fl.b.len() % 4) % 4;
            while p > 0 {
                ref fl.u8(240 + p);
                p -= 1;
            }
            j += 1;
        }
        let flIdx = tpiAdd(ref t, LF_FIELDLIST, fl.b, 0, false);
        var b = dwarf.newBuf();
        ref b.u16(nf);
        ref b.u16(0);
        ref b.u32(flIdx);
        ref b.u32(0);
        ref b.u32(0);
        numeric(ref b, ts.size[d]);
        ref b.str(ts.name[d]);
        i = tpiAdd(ref t, LF_STRUCTURE, b.b, hashStringV1(ts.name[d]), true);
    }
    ref t.idx.put(d, i);
    i
}

// fwdRef returns a forward reference to a struct, which pointers use so
// that types may refer to themselves.
fn fwdRef(ref Tpi t, ref ir.DbgTypes ts, int d) : int {
    let have = t.fwd.get(d);
    if have >= 0 { return have; }
    var b = dwarf.newBuf();
    ref b.u16(0);
    ref b.u16(128);
    ref b.u32(0);
    ref b.u32(0);
    ref b.u32(0);
    numeric(ref b, 0);
    ref b.str(ts.name[d]);
    let i = tpiAdd(ref t, LF_STRUCTURE, b.b, 0, false);
    ref t.fwd.put(d, i);
    ref t.fwds.push(d);
    i
}

// tpiStreams returns the TPI (or IPI) stream; hash receives its hash
// stream.
fn tpiStreams(ref Tpi t, ref ir.DbgTypes ts, int hashIdx, ref List<u8> hash) : List<u8> {
    // define the structs that only pointers refer to
    var i = 0;
    while i < t.fwds.len() {
        tpiTyp(ref t, ref ts, t.fwds[i]);
        i += 1;
    }
    let buckets = 262143;
    var recs = dwarf.newBuf();
    var offs = dwarf.newBuf();
    var next = 0;
    i = 0;
    while i < t.recs.len() {
        if recs.b.len() >= next {
            ref offs.u32(4096 + i);
            ref offs.u32(recs.b.len());
            next = recs.b.len() + 8192;
        }
        ref recs.bytes(t.recs[i]);
        i += 1;
    }
    var hv = dwarf.newBuf();
    for h in t.hashes { ref hv.u32(h % buckets); }
    var b = dwarf.newBuf();
    ref b.u32(20040203);
    ref b.u32(56);
    ref b.u32(4096);
    ref b.u32(4096 + t.recs.len());
    ref b.u32(recs.b.len());
    if hashIdx == INVALID_INDEX || t.recs.len() == 0 { ref b.u16(INVALID_INDEX); } else { ref b.u16(hashIdx); }
    ref b.u16(INVALID_INDEX);
    ref b.u32(4);
    ref b.u32(buckets);
    ref b.u32(0);
    ref b.u32(hv.b.len());
    ref b.u32(hv.b.len());
    ref b.u32(offs.b.len());
    ref b.u32(hv.b.len() + offs.b.len());
    ref b.u32(0);
    ref b.bytes(recs.b);
    hash = hv.b;
    for x in offs.b { ref hash.push(x); }
    b.b
}

// msfBytes lays out the streams in an MSF 7.0 file.
fn msfBytes(view Msf m) : List<u8> {
    var next = 3;
    var streamBlocks = List<List<int>>();
    for s in m.streams { ref streamBlocks.push(blocksOf(ref next, s.len())); }
    var dir = dwarf.newBuf();
    ref dir.u32(m.streams.len());
    for s in m.streams { ref dir.u32(s.len()); }
    for bs in streamBlocks {
        for b in bs { ref dir.u32(b); }
    }
    let dirBlocks = blocksOf(ref next, dir.b.len());
    let mapBlock = alloc(ref next);
    let nblocks = next;
    var out = zeros(nblocks * MSF_BLOCK);
    var i = 0;
    while i < m.streams.len() {
        putBlocks(ref out, streamBlocks[i], m.streams[i]);
        i += 1;
    }
    putBlocks(ref out, dirBlocks, dir.b);
    i = 0;
    while i < dirBlocks.len() {
        put32(ref out, mapBlock * MSF_BLOCK + 4 * i, dirBlocks[i]);
        i += 1;
    }
    // free block map 1: a bit per block, set when free; it lives in block
    // 1 of each 4096-block interval
    i = 0;
    while i * 8 < nblocks || i % MSF_BLOCK != 0 {
        var x = 0;
        var j = 0;
        while j < 8 {
            if i * 8 + j >= nblocks { x |= 1 << j; }
            j += 1;
        }
        let blk = 1 + (i / MSF_BLOCK) * MSF_BLOCK;
        if blk >= nblocks { break; }
        out[blk * MSF_BLOCK + i % MSF_BLOCK] = u8(x);
        i += 1;
    }
    // free block map 2 is unused: all free
    i = 2;
    while i < nblocks {
        var j = 0;
        while j < MSF_BLOCK {
            out[i * MSF_BLOCK + j] = u8(255);
            j += 1;
        }
        i += MSF_BLOCK;
    }
    let magic = "Microsoft C/C++ MSF 7.00\r\n";
    i = 0;
    while i < magic.len() {
        out[i] = magic.byteAt(i);
        i += 1;
    }
    out[i] = u8(26);
    out[i + 1] = u8(68);
    out[i + 2] = u8(83);
    put32(ref out, 32, MSF_BLOCK);
    put32(ref out, 36, 1);
    put32(ref out, 40, nblocks);
    put32(ref out, 44, dir.b.len());
    put32(ref out, 48, 0);
    put32(ref out, 52, mapBlock);
    out
}

fn put32(ref List<u8> b, int o, int v) {
    var i = 0;
    while i < 4 {
        b[o + i] = u8((v >> (8 * i)) & 255);
        i += 1;
    }
}

fn alloc(ref int next) : int {
    while next % MSF_BLOCK == 1 || next % MSF_BLOCK == 2 { next += 1; }
    let b = next;
    next += 1;
    b
}

fn blocksOf(ref int next, int n) : List<int> {
    var bs = List<int>();
    var i = 0;
    while i < n {
        ref bs.push(alloc(ref next));
        i += MSF_BLOCK;
    }
    bs
}

fn putBlocks(ref List<u8> out, view List<int> blocks, view List<u8> data) {
    var i = 0;
    while i < blocks.len() {
        var end = (i + 1) * MSF_BLOCK;
        if end > data.len() { end = data.len(); }
        var k = i * MSF_BLOCK;
        let base = blocks[i] * MSF_BLOCK - i * MSF_BLOCK;
        while k < end {
            out[base + k] = data[k];
            k += 1;
        }
        i += 1;
    }
}
