// mwasm.wobj: links wasm32 relocatable objects (what clang --target=wasm32
// -c writes) and ar archives of them into the module bic writes (#797).
//
// An object is a wasm module with a "linking" section (its symbols, its
// data segments' names and alignments, its init functions) and reloc.CODE
// and reloc.DATA sections naming the places in code and data that hold a
// function index, a type index, a global index, a table slot or a memory
// address. clang pads every such LEB128 to 5 bytes, so each is rewritten
// where it stands. The objects' functions follow the module's own, their
// data segments follow its globals, the functions whose address they take
// join its table, and they share its memory, table and __stack_pointer.
// Their undefined symbols resolve against each other, the program's
// functions and globals (an export c fn by its C name) and, for functions
// nothing defines, the JS runtime's env (malloc, free, ... and what a
// @link(js: ...) file adds). An archive member is linked when it defines
// something needed, until nothing changes.

import util;
import std.io.fs;

const SYM_FUNCTION = 0;
const SYM_DATA = 1;
const SYM_GLOBAL = 2;
const SYM_SECTION = 3;

const F_WEAK = 1;
const F_LOCAL = 2;
const F_UNDEFINED = 16;
const F_EXPLICIT_NAME = 64;

const R_FUNCTION_INDEX_LEB = 0;
const R_TABLE_INDEX_SLEB = 1;
const R_TABLE_INDEX_I32 = 2;
const R_MEMORY_ADDR_LEB = 3;
const R_MEMORY_ADDR_SLEB = 4;
const R_MEMORY_ADDR_I32 = 5;
const R_TYPE_INDEX_LEB = 6;
const R_GLOBAL_INDEX_LEB = 7;
const R_FUNCTION_OFFSET_I32 = 8;
const R_SECTION_OFFSET_I32 = 9;
const R_GLOBAL_INDEX_I32 = 13;
const R_TABLE_NUMBER_LEB = 20;
const R_FUNCTION_INDEX_I32 = 26;

// Obj is one relocatable object.
struct Obj {
    str file;
    List<List<int>> tParams;
    List<List<int>> tResults;
    // imported functions (module, name, type) and globals (name)
    List<str> fImp;
    List<int> fImpType;
    List<str> gImp;
    // defined functions: type, and the body's bytes in code
    List<int> fType;
    List<u8> code;
    List<int> bodyStart;
    List<int> bodyEnd;
    // defined globals: value type, mutable, init expression (with its end)
    List<int> gType;
    List<bool> gMut;
    List<List<u8>> gInit;
    // data segments: their bytes in data, name, alignment (log2)
    List<u8> data;
    List<int> segStart;
    List<int> segLen;
    List<str> segName;
    List<int> segAlign;
    // symbols
    List<int> sKind;
    List<int> sFlags;
    List<int> sIndex;
    List<str> sName;
    List<int> sSeg;
    List<int> sOff;
    // relocations of code (rData false) and data
    List<bool> rData;
    List<int> rType;
    List<int> rOff;
    List<int> rIdx;
    List<int> rAdd;
    // init functions (priority, symbol)
    List<int> initPrio;
    List<int> initSym;
    // which sections are the code and data sections (by section index)
    int codeSec;
    int dataSec;
    bool lazy;
    bool linked;
}

fn newObj(str file) : Obj {
    Obj { file: file, tParams: List<List<int>>(), tResults: List<List<int>>(), fImp: List<str>(), fImpType: List<int>(), gImp: List<str>(),
        fType: List<int>(), code: List<u8>(), bodyStart: List<int>(), bodyEnd: List<int>(), gType: List<int>(), gMut: List<bool>(), gInit: List<List<u8>>(),
        data: List<u8>(), segStart: List<int>(), segLen: List<int>(), segName: List<str>(), segAlign: List<int>(),
        sKind: List<int>(), sFlags: List<int>(), sIndex: List<int>(), sName: List<str>(), sSeg: List<int>(), sOff: List<int>(),
        rData: List<bool>(), rType: List<int>(), rOff: List<int>(), rIdx: List<int>(), rAdd: List<int>(), initPrio: List<int>(), initSym: List<int>(),
        codeSec: -1, dataSec: -1, lazy: false, linked: false }
}

impl Obj {
    fn defined(view self, int s) : bool { self.sFlags[s] & F_UNDEFINED == 0 }
    fn local(view self, int s) : bool { self.sFlags[s] & F_LOCAL != 0 }
    fn weak(view self, int s) : bool { self.sFlags[s] & F_WEAK != 0 }
    fn nFuncImports(view self) : int { self.fImp.len() }
}

// Rd reads a byte list.
struct Rd {
    List<u8> b;
    int p;
    int end;
    bool bad;
}

impl Rd {
    fn byte(ref self) : int {
        if self.p >= self.end {
            self.bad = true;
            return 0;
        }
        let x = int(self.b[self.p]);
        self.p += 1;
        x
    }

    fn u32(ref self) : int {
        var r = 0;
        var sh = 0;
        while true {
            let x = ref self.byte();
            r = r | ((x & 127) << sh);
            sh += 7;
            if x & 128 == 0 || self.bad || sh > 63 { break; }
        }
        r
    }

    fn s64(ref self) : int {
        var r = 0;
        var sh = 0;
        var x = 0;
        while true {
            x = ref self.byte();
            r = r | ((x & 127) << sh);
            sh += 7;
            if x & 128 == 0 || self.bad || sh > 63 { break; }
        }
        if sh < 64 && x & 64 != 0 { r = r | (-1 << sh); }
        r
    }

    fn name(ref self) : str {
        let n = ref self.u32();
        if self.p + n > self.end {
            self.bad = true;
            return "";
        }
        let s = strAt(self.b, self.p, n);
        self.p += n;
        s
    }

    fn limits(ref self) {
        let fl = ref self.byte();
        let lo = ref self.u32();
        if fl & 1 != 0 { let hi = ref self.u32(); }
    }

    // initExpr skips a constant expression and returns its bytes.
    fn initExpr(ref self) : List<u8> {
        let s = self.p;
        while !self.bad {
            let op = ref self.byte();
            if op == 0x0B { break; }
            if op == 0x41 || op == 0x42 { let v = ref self.s64(); }
            else if op == 0x43 { self.p += 4; }
            else if op == 0x44 { self.p += 8; }
            else if op == 0x23 { let g = ref self.u32(); }
            else { self.bad = true; }
        }
        sliceOf(self.b, s, self.p)
    }
}

fn strAt(view List<u8> d, int o, int n) : str {
    if n <= 0 { return ""; }
    unsafe { core.strFromBytes(d.slot(o), n) }
}

fn sliceOf(view List<u8> d, int a, int b) : List<u8> {
    var r = List<u8>.withCapacity(b - a);
    var i = a;
    while i < b {
        ref r.push(d[i]);
        i += 1;
    }
    r
}

// loadFiles reads the objects and archives in files (archive members are
// lazy: linked when they define something needed).
fn loadFiles(view List<str> files, ref List<Obj> objs) : str {
    for f in files {
        let bytes = match unsafe { fs.read(f) } {
            Ok(b) => b,
            Err(e) => { return "{f}: {e}"; },
        };
        if bytes.len() >= 8 && strAt(bytes, 0, 8) == "!<arch>\n" {
            let err = loadArchive(f, bytes, ref objs);
            if err != "" { return err; }
        } else {
            var o = newObj(f);
            let err = parse(bytes, ref o);
            if err != "" { return err; }
            ref objs.push(o);
        }
    }
    ""
}

fn loadArchive(str file, view List<u8> b, ref List<Obj> objs) : str {
    var p = 8;
    var longNames = List<u8>();
    while p + 60 <= b.len() {
        let rawName = strAt(b, p, 16).trimEnd();
        let size = parseDec(strAt(b, p + 48, 10).trim());
        var start = p + 60;
        var n = size;
        var name = rawName;
        if rawName.startsWith("#1/") {
            // BSD: the name follows the header
            let nl = parseDec(rawName.sub(3, rawName.len()));
            name = strAt(b, start, nl).trimEnd();
            start += nl;
            n -= nl;
        } else if rawName == "//" {
            longNames = sliceOf(b, start, start + n);
        } else if rawName.startsWith("/") && rawName.len() > 1 {
            let off = parseDec(rawName.sub(1, rawName.len()));
            var e = off;
            while e < longNames.len() && longNames[e] != u8(10) { e += 1; }
            name = strAt(longNames, off, e - off);
        }
        if name.endsWith("/") { name = name.sub(0, name.len() - 1); }
        if rawName != "/" && rawName != "//" && rawName != "/SYM64/" && n >= 8 && b[start] == u8(0) && b[start + 1] == u8(97) && b[start + 2] == u8(115) && b[start + 3] == u8(109) {
            var o = newObj("{file}({name})");
            o.lazy = true;
            let err = parse(sliceOf(b, start, start + n), ref o);
            if err != "" { return err; }
            ref objs.push(o);
        }
        p += 60 + size;
        if p % 2 == 1 { p += 1; }
    }
    ""
}

fn parseDec(view str s) : int {
    var r = 0;
    for c in s.bytes() {
        if c < u8(48) || c > u8(57) { break; }
        r = r * 10 + int(c) - 48;
    }
    r
}

// parse reads one object.
fn parse(List<u8> bytes, ref Obj o) : str {
    if bytes.len() < 8 || bytes[0] != u8(0) || bytes[1] != u8(97) || bytes[2] != u8(115) || bytes[3] != u8(109) {
        return "{o.file}: not a WebAssembly object (build it with clang --target=wasm32 -c)";
    }
    let total = bytes.len();
    var r = Rd { b: bytes, p: 8, end: total, bad: false };
    var secIdx = 0;
    var haveLinking = false;
    while r.p < total && !r.bad {
        let id = ref r.byte();
        let size = ref r.u32();
        let start = r.p;
        let end = start + size;
        r.end = end;
        if id == 0 {
            let nm = ref r.name();
            if nm == "linking" {
                haveLinking = true;
                let err = parseLinking(ref r, ref o);
                if err != "" { return err; }
            } else if nm.startsWith("reloc.") {
                parseReloc(ref r, ref o);
            }
        } else if id == 1 {
            let n = ref r.u32();
            for i in 0..n {
                let form = ref r.byte();
                var ps = List<int>();
                var rs = List<int>();
                let np = ref r.u32();
                for j in 0..np { ref ps.push(ref r.byte()); }
                let nr = ref r.u32();
                for j in 0..nr { ref rs.push(ref r.byte()); }
                ref o.tParams.push(ps);
                ref o.tResults.push(rs);
            }
        } else if id == 2 {
            let n = ref r.u32();
            for i in 0..n {
                let module = ref r.name();
                let field = ref r.name();
                let kind = ref r.byte();
                if kind == 0 {
                    ref o.fImp.push(field);
                    ref o.fImpType.push(ref r.u32());
                } else if kind == 1 {
                    let et = ref r.byte();
                    ref r.limits();
                } else if kind == 2 {
                    ref r.limits();
                } else if kind == 3 {
                    let vt = ref r.byte();
                    let mt = ref r.byte();
                    ref o.gImp.push(field);
                } else {
                    return "{o.file}: import {module}.{field} of a kind bic does not link (tags, exceptions)";
                }
            }
        } else if id == 3 {
            let n = ref r.u32();
            for i in 0..n { ref o.fType.push(ref r.u32()); }
        } else if id == 6 {
            let n = ref r.u32();
            for i in 0..n {
                ref o.gType.push(ref r.byte());
                ref o.gMut.push(ref r.byte() == 1);
                ref o.gInit.push(ref r.initExpr());
            }
        } else if id == 10 {
            o.codeSec = secIdx;
            o.code = sliceOf(bytes, start, end);
            var cr = Rd { b: o.code.clone(), p: 0, end: size, bad: false };
            let n = ref cr.u32();
            for i in 0..n {
                let bs = ref cr.u32();
                ref o.bodyStart.push(cr.p);
                ref o.bodyEnd.push(cr.p + bs);
                cr.p += bs;
            }
            if cr.bad { return "{o.file}: bad code section"; }
        } else if id == 11 {
            o.dataSec = secIdx;
            o.data = sliceOf(bytes, start, end);
            var dr = Rd { b: o.data.clone(), p: 0, end: size, bad: false };
            let n = ref dr.u32();
            for i in 0..n {
                let fl = ref dr.u32();
                if fl == 2 { let mi = ref dr.u32(); }
                if fl != 1 { let ex = ref dr.initExpr(); }
                let len = ref dr.u32();
                ref o.segStart.push(dr.p);
                ref o.segLen.push(len);
                dr.p += len;
            }
            if dr.bad { return "{o.file}: bad data section"; }
        }
        r.p = end;
        r.end = total;
        secIdx += 1;
    }
    if r.bad { return "{o.file}: truncated or malformed object"; }
    if !haveLinking { return "{o.file}: a linked wasm module, not an object (it has no linking section: build it with -c)"; }
    while o.segName.len() < o.segStart.len() {
        ref o.segName.push(".data");
        ref o.segAlign.push(3);
    }
    ""
}

fn parseLinking(ref Rd r, ref Obj o) : str {
    let ver = ref r.u32();
    if ver != 2 { return "{o.file}: linking metadata version {ver} (bic reads version 2)"; }
    let end = r.end;
    while r.p < end && !r.bad {
        let kind = ref r.byte();
        let size = ref r.u32();
        let next = r.p + size;
        if kind == 8 {
            let n = ref r.u32();
            for i in 0..n {
                let k = ref r.byte();
                let fl = ref r.u32();
                ref o.sKind.push(k);
                ref o.sFlags.push(fl);
                var idx = -1;
                var nm = "";
                var seg = -1;
                var off = 0;
                if k == SYM_FUNCTION || k == SYM_GLOBAL || k == 4 || k == 5 {
                    idx = ref r.u32();
                    if fl & F_UNDEFINED == 0 || fl & F_EXPLICIT_NAME != 0 { nm = ref r.name(); }
                } else if k == SYM_DATA {
                    nm = ref r.name();
                    if fl & F_UNDEFINED == 0 {
                        seg = ref r.u32();
                        off = ref r.u32();
                        let sz = ref r.u32();
                    }
                } else if k == SYM_SECTION {
                    idx = ref r.u32();
                }
                ref o.sIndex.push(idx);
                ref o.sName.push(nm);
                ref o.sSeg.push(seg);
                ref o.sOff.push(off);
            }
        } else if kind == 5 {
            let n = ref r.u32();
            for i in 0..n {
                ref o.segName.push(ref r.name());
                ref o.segAlign.push(ref r.u32());
                let fl = ref r.u32();
            }
        } else if kind == 6 {
            let n = ref r.u32();
            for i in 0..n {
                ref o.initPrio.push(ref r.u32());
                ref o.initSym.push(ref r.u32());
            }
        }
        r.p = next;
    }
    // an undefined function or global without an explicit name has its
    // import's name
    for s in 0..o.sKind.len() {
        if o.sName[s] != "" || o.defined(s) { continue; }
        if o.sKind[s] == SYM_FUNCTION && o.sIndex[s] < o.fImp.len() { o.sName[s] = o.fImp[o.sIndex[s]]; }
        if o.sKind[s] == SYM_GLOBAL && o.sIndex[s] < o.gImp.len() { o.sName[s] = o.gImp[o.sIndex[s]]; }
    }
    ""
}

fn parseReloc(ref Rd r, ref Obj o) {
    let sec = ref r.u32();
    let n = ref r.u32();
    for i in 0..n {
        let t = ref r.byte();
        let off = ref r.u32();
        let idx = ref r.u32();
        var add = 0;
        if t == 3 || t == 4 || t == 5 || t == 8 || t == 9 || t == 11 || t == 14 || t == 15 || t == 16 || t == 17 || t == 21 || t == 22 || t == 23 || t == 25 {
            add = ref r.s64();
        }
        ref o.rData.push(sec == o.dataSec);
        ref o.rType.push(if sec == o.codeSec || sec == o.dataSec { t } else { -1 });
        ref o.rOff.push(off);
        ref o.rIdx.push(idx);
        ref o.rAdd.push(add);
    }
}

// ---------------------------------------------------------------- resolution

// Defs maps the global names the objects define to (object, symbol).
struct Defs {
    util.StrMap fnObj;
    util.StrMap fnSym;
    util.StrMap dataObj;
    util.StrMap dataSym;
}

fn newDefs() : Defs { Defs { fnObj: util.StrMap.new(), fnSym: util.StrMap.new(), dataObj: util.StrMap.new(), dataSym: util.StrMap.new() } }

// select links the objects given outright and the archive members that
// define what is needed (the module's imports, given as needed, and the
// linked objects' undefined symbols), and fills defs; err for a symbol two
// objects define.
fn select(ref List<Obj> objs, view List<str> needed, view util.StrMap moduleDefs, ref Defs defs) : str {
    var want = util.StrMap.new();
    for n in needed { ref want.put(n, 1); }
    for i in 0..objs.len() {
        if !objs[i].lazy { objs[i].linked = true; }
    }
    var changed = true;
    while changed {
        changed = false;
        for i in 0..objs.len() {
            if !objs[i].linked { continue; }
            for s in 0..objs[i].sKind.len() {
                if !objs[i].defined(s) && objs[i].sName[s] != "" { ref want.put(objs[i].sName[s], 1); }
            }
        }
        for i in 0..objs.len() {
            if objs[i].linked { continue; }
            for s in 0..objs[i].sKind.len() {
                let o = objs[i];
                if o.defined(s) && !o.local(s) && (o.sKind[s] == SYM_FUNCTION || o.sKind[s] == SYM_DATA) && want.has(o.sName[s]) && !moduleDefs.has(o.sName[s]) && !definedBy(objs, o.sName[s]) {
                    objs[i].linked = true;
                    changed = true;
                    break;
                }
            }
        }
    }
    for i in 0..objs.len() {
        if !objs[i].linked { continue; }
        for s in 0..objs[i].sKind.len() {
            let o = objs[i];
            if !o.defined(s) || o.local(s) || o.sName[s] == "" { continue; }
            let k = o.sKind[s];
            if k != SYM_FUNCTION && k != SYM_DATA { continue; }
            let nm = o.sName[s];
            if moduleDefs.has(nm) { return "{o.file}: {nm} is defined both here and in the program"; }
            let isFn = k == SYM_FUNCTION;
            let have = if isFn { defs.fnObj.get(nm) } else { defs.dataObj.get(nm) };
            if have >= 0 {
                let hs = if isFn { defs.fnSym.get(nm) } else { defs.dataSym.get(nm) };
                if objs[have].weak(hs) && !o.weak(s) {
                    // a strong definition replaces a weak one
                } else if o.weak(s) || objs[have].weak(hs) {
                    continue;
                } else {
                    return "{nm} is defined twice: in {objs[have].file} and {o.file}";
                }
            }
            if isFn {
                ref defs.fnObj.put(nm, i);
                ref defs.fnSym.put(nm, s);
            } else {
                ref defs.dataObj.put(nm, i);
                ref defs.dataSym.put(nm, s);
            }
        }
    }
    ""
}

fn definedBy(view List<Obj> objs, view str nm) : bool {
    for o in objs {
        if !o.linked { continue; }
        for s in 0..o.sKind.len() {
            if o.defined(s) && !o.local(s) && o.sName[s] == nm { return true; }
        }
    }
    false
}

// ---------------------------------------------------------------- patching

// putLeb5 writes x as a 5-byte (padded) LEB128 at p, signed or not.
fn putLeb5(ref List<u8> b, int p, int x, bool signed) {
    var v = x;
    for i in 0..5 {
        var byte = v & 127;
        v = v >> 7;
        if i < 4 { byte = byte | 128; }
        b[p + i] = u8.wrap(byte);
    }
    if !signed && x < 0 { b[p + 4] = u8.wrap(int(b[p + 4]) & 15); }
}

fn putI32(ref List<u8> b, int p, int x) {
    for i in 0..4 { b[p + i] = u8.wrap(x >> (8 * i)); }
}

// ---------------------------------------------------------------- layout

// Layout is where the linked objects land in the module: each object's
// first function index and global index, its types' indexes, and its
// data segments' addresses.
struct Layout {
    List<int> fnBase;
    List<int> gBase;
    List<List<int>> typeMap;
    List<List<int>> segAddr;
}

fn newLayout(int n) : Layout {
    Layout { fnBase: util.ints(n, -1), gBase: util.ints(n, -1), typeMap: List<List<int>>(), segAddr: List<List<int>>() }
}

// LIBC_SHIMS are the C library functions a module made by bic provides
// for objects itself (clang calls them for struct copies and such).
fn libcShims() : List<str> { ["memcpy", "memmove", "memset", "memcmp", "strlen"] }

// funcKey names function symbol s of object oi in the module's function
// index (wf.Mod.funcIdx): its name, or a name of its own for a local one.
fn funcKey(view List<Obj> objs, int oi, int s) : str {
    let o = objs[oi];
    if o.defined(s) && o.local(s) { return "{o.file}#{oi}:{o.sName[s]}#{s}"; }
    o.sName[s]
}

// funcOf is the module function index of function symbol s of object oi.
fn funcOf(view List<Obj> objs, view Defs defs, view Layout lay, view util.StrMap funcIdx, int oi, int s) : int {
    let o = objs[oi];
    if o.defined(s) {
        if !o.local(s) && defs.fnObj.get(o.sName[s]) >= 0 {
            // a weak definition another object overrides
            let d = defs.fnObj.get(o.sName[s]);
            let ds = defs.fnSym.get(o.sName[s]);
            return lay.fnBase[d] + objs[d].sIndex[ds] - objs[d].nFuncImports();
        }
        return lay.fnBase[oi] + o.sIndex[s] - o.nFuncImports();
    }
    let d = defs.fnObj.get(o.sName[s]);
    if d >= 0 {
        let ds = defs.fnSym.get(o.sName[s]);
        return lay.fnBase[d] + objs[d].sIndex[ds] - objs[d].nFuncImports();
    }
    funcIdx.get(o.sName[s])
}

// dataOf is the address of data symbol s of object oi, or -1 when nothing
// defines it (0 for a weak one).
fn dataOf(view List<Obj> objs, view Defs defs, view Layout lay, view util.StrMap globalAddr, int oi, int s) : int {
    let o = objs[oi];
    if o.defined(s) && (o.local(s) || defs.dataObj.get(o.sName[s]) < 0) { return lay.segAddr[oi][o.sSeg[s]] + o.sOff[s]; }
    let d = defs.dataObj.get(o.sName[s]);
    if d >= 0 {
        let ds = defs.dataSym.get(o.sName[s]);
        return lay.segAddr[d][objs[d].sSeg[ds]] + objs[d].sOff[ds];
    }
    let a = globalAddr.get(o.sName[s]);
    if a >= 0 { return a; }
    if o.weak(s) { return 0; }
    -1
}

// relocate rewrites every relocated place of the linked objects' code and
// data. table and tableIdx are the module's table (slot 0 null), which
// takes the functions whose address an object takes.
fn relocate(ref List<Obj> objs, view Defs defs, view Layout lay, view util.StrMap funcIdx, view util.StrMap globalAddr, ref List<str> table, ref util.StrMap tableIdx) : str {
    for oi in 0..objs.len() {
        if !objs[oi].linked { continue; }
        var i = 0;
        while i < objs[oi].rType.len() {
            let t = objs[oi].rType[i];
            let off = objs[oi].rOff[i];
            let x = objs[oi].rIdx[i];
            let inData = objs[oi].rData[i];
            i += 1;
            if t < 0 { continue; }
            var v = 0;
            if t == R_FUNCTION_INDEX_LEB || t == R_FUNCTION_INDEX_I32 {
                v = funcOf(objs, defs, lay, funcIdx, oi, x);
                if v < 0 { return "{objs[oi].file}: undefined function {objs[oi].sName[x]}"; }
            } else if t == R_TABLE_INDEX_SLEB || t == R_TABLE_INDEX_I32 {
                let o = objs[oi];
                var key = funcKey(objs, oi, x);
                if !o.defined(x) && defs.fnObj.get(o.sName[x]) < 0 && funcIdx.get(key) < 0 {
                    return "{o.file}: the address of {o.sName[x]} is taken, and nothing defines it";
                }
                v = tableIdx.get(key);
                if v < 0 {
                    v = table.len();
                    ref tableIdx.put(key, v);
                    ref table.push(key);
                }
            } else if t == R_MEMORY_ADDR_LEB || t == R_MEMORY_ADDR_SLEB || t == R_MEMORY_ADDR_I32 {
                let a = dataOf(objs, defs, lay, globalAddr, oi, x);
                if a < 0 { return "{objs[oi].file}: undefined symbol {objs[oi].sName[x]}"; }
                v = a + objs[oi].rAdd[i - 1];
            } else if t == R_TYPE_INDEX_LEB {
                v = lay.typeMap[oi][x];
            } else if t == R_GLOBAL_INDEX_LEB || t == R_GLOBAL_INDEX_I32 {
                let gi = objs[oi].sIndex[x];
                if gi < objs[oi].gImp.len() {
                    if objs[oi].gImp[gi] != "__stack_pointer" { return "{objs[oi].file}: imports global {objs[oi].gImp[gi]}, which bic does not provide (build without -fPIC or thread-local variables)"; }
                    v = 0;
                } else {
                    v = lay.gBase[oi] + gi - objs[oi].gImp.len();
                }
            } else if t == R_TABLE_NUMBER_LEB {
                v = 0;
            } else {
                return "{objs[oi].file}: relocation type {t} is not supported (build with clang --target=wasm32 -c, without -fPIC)";
            }
            if inData {
                if t == R_TABLE_INDEX_I32 || t == R_MEMORY_ADDR_I32 || t == R_FUNCTION_INDEX_I32 || t == R_GLOBAL_INDEX_I32 { putI32(ref objs[oi].data, off, v); }
                else { putLeb5(ref objs[oi].data, off, v, t == R_TABLE_INDEX_SLEB || t == R_MEMORY_ADDR_SLEB); }
            } else {
                if t == R_TABLE_INDEX_I32 || t == R_MEMORY_ADDR_I32 || t == R_FUNCTION_INDEX_I32 || t == R_GLOBAL_INDEX_I32 { putI32(ref objs[oi].code, off, v); }
                else { putLeb5(ref objs[oi].code, off, v, t == R_TABLE_INDEX_SLEB || t == R_MEMORY_ADDR_SLEB); }
            }
        }
    }
    ""
}
