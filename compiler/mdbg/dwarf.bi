// dwarf: DWARF 4 sections (.debug_info, .debug_abbrev, .debug_line,
// .debug_loc, .debug_aranges) for ELF executables (a port of
// compiler/dbg/dwarf.go).

import util;
import mir.eval;
import mir.ir;
import mdbg.dbg;

const DW_TAG_ARRAY_TYPE = 1;
const DW_TAG_FORMAL_PARAM = 5;
const DW_TAG_MEMBER = 13;
const DW_TAG_POINTER_TYPE = 15;
const DW_TAG_COMPILE_UNIT = 17;
const DW_TAG_STRUCT_TYPE = 19;
const DW_TAG_SUBRANGE_TYPE = 33;
const DW_TAG_BASE_TYPE = 36;
const DW_TAG_SUBPROGRAM = 46;
const DW_TAG_VARIABLE = 52;
const DW_CHILDREN_NO = 0;
const DW_CHILDREN_YES = 1;
const DW_AT_LOCATION = 2;
const DW_AT_NAME = 3;
const DW_AT_BYTE_SIZE = 11;
const DW_AT_STMT_LIST = 16;
const DW_AT_LOW_PC = 17;
const DW_AT_HIGH_PC = 18;
const DW_AT_LANGUAGE = 19;
const DW_AT_COMP_DIR = 27;
const DW_AT_PRODUCER = 37;
const DW_AT_COUNT = 55;
const DW_AT_DATA_MEMBER_LOC = 56;
const DW_AT_DECL_FILE = 58;
const DW_AT_DECL_LINE = 59;
const DW_AT_ENCODING = 62;
const DW_AT_EXTERNAL = 63;
const DW_AT_FRAME_BASE = 64;
const DW_AT_TYPE = 73;
const DW_AT_ARTIFICIAL = 52;
const DW_FORM_ADDR = 1;
const DW_FORM_DATA2 = 5;
const DW_FORM_DATA8 = 7;
const DW_FORM_STRING = 8;
const DW_FORM_DATA1 = 11;
const DW_FORM_FLAG = 12;
const DW_FORM_UDATA = 15;
const DW_FORM_REF4 = 19;
const DW_FORM_SEC_OFFSET = 23;
const DW_FORM_EXPRLOC = 24;
const DW_ATE_BOOLEAN = 2;
const DW_ATE_FLOAT = 4;
const DW_ATE_SIGNED = 5;
const DW_ATE_UNSIGNED = 8;
const DW_ATE_UTF = 16;
const DW_LANG_C99 = 12;
const DW_OP_DEREF = 6;
const DW_OP_REG0 = 80;
const DW_OP_BREG0 = 112;
const DW_OP_REGX = 144;
const DW_OP_BREGX = 146;
const DW_OP_IMPLICIT_VALUE = 158;
const DW_LNS_COPY = 1;
const DW_LNS_ADVANCE_PC = 2;
const DW_LNS_ADVANCE_LINE = 3;
const DW_LNS_SET_FILE = 4;
const DW_LNS_SET_COLUMN = 5;
const DW_LNE_END_SEQUENCE = 1;
const DW_LNE_SET_ADDRESS = 2;
const LINE_OPCODE_BASE = 13;

// abbreviation codes
const AB_CU = 1;
const AB_SUB = 2;
const AB_VAR = 6;
const AB_BASE = 18;
const AB_PTR = 19;
const AB_PTR_VOID = 20;
const AB_STRUCT = 21;
const AB_STRUCT_OPAQUE = 22;
const AB_MEMBER = 23;
const AB_ARRAY = 24;
const AB_SUBRANGE = 25;

// Buf is a little-endian byte writer.
struct Buf {
    List<u8> b;
}

fn newBuf() : Buf { Buf { b: List<u8>() } }

impl Buf {
    fn u8(ref self, int x) { ref self.b.push(u8(x & 255)); }

    fn le(ref self, int x, int n) {
        var i = 0;
        while i < n {
            ref self.b.push(u8((x >> (8 * i)) & 255));
            i += 1;
        }
    }

    fn u16(ref self, int x) { ref self.le(x, 2); }
    fn u32(ref self, int x) { ref self.le(x, 4); }
    fn u64(ref self, int x) { ref self.le(x, 8); }

    fn bytes(ref self, view List<u8> x) {
        for c in x { ref self.b.push(c); }
    }

    fn str(ref self, view str s) {
        var i = 0;
        while i < s.len() {
            ref self.b.push(s.byteAt(i));
            i += 1;
        }
        ref self.b.push(u8(0));
    }

    fn flag(ref self, bool x) { if x { ref self.u8(1); } else { ref self.u8(0); } }

    fn uleb(ref self, int x0) {
        var x = x0;
        while true {
            var c = x & 127;
            x = eval.lshr(x, 7);
            if x != 0 { c |= 128; }
            ref self.b.push(u8(c));
            if x == 0 { return; }
        }
    }

    fn sleb(ref self, int x0) {
        var x = x0;
        while true {
            let c = x & 127;
            x = x >> 7;
            if (x == 0 && (c & 64) == 0) || (x == -1 && (c & 64) != 0) {
                ref self.b.push(u8(c));
                return;
            }
            ref self.b.push(u8(c | 128));
        }
    }

    fn put32(ref self, int at, int v) {
        var i = 0;
        while i < 4 {
            self.b[at + i] = u8((v >> (8 * i)) & 255);
            i += 1;
        }
    }
}

fn def(ref Buf b, int code, int tag, int children, view List<int> attrs) {
    ref b.uleb(code);
    ref b.uleb(tag);
    ref b.u8(children);
    var i = 0;
    while i < attrs.len() {
        ref b.uleb(attrs[i]);
        ref b.uleb(attrs[i + 1]);
        i += 2;
    }
    ref b.u8(0);
    ref b.u8(0);
}

fn ints(view List<int> a, int x, int y) : List<int> {
    var r = a;
    ref r.push(x);
    ref r.push(y);
    r
}

fn abbrevs() : List<u8> {
    var b = newBuf();
    var cu = List<int>();
    for x in [DW_AT_PRODUCER, DW_FORM_STRING, DW_AT_LANGUAGE, DW_FORM_DATA2, DW_AT_NAME, DW_FORM_STRING,
            DW_AT_COMP_DIR, DW_FORM_STRING, DW_AT_LOW_PC, DW_FORM_ADDR, DW_AT_HIGH_PC, DW_FORM_DATA8, DW_AT_STMT_LIST, DW_FORM_SEC_OFFSET] { ref cu.push(x); }
    def(ref b, AB_CU, DW_TAG_COMPILE_UNIT, DW_CHILDREN_YES, cu);
    var nd = 0;
    while nd < 2 {
        var a = ints(List<int>(), DW_AT_NAME, DW_FORM_STRING);
        if nd == 0 {
            a = ints(a, DW_AT_DECL_FILE, DW_FORM_UDATA);
            a = ints(a, DW_AT_DECL_LINE, DW_FORM_UDATA);
        }
        a = ints(a, DW_AT_LOW_PC, DW_FORM_ADDR);
        a = ints(a, DW_AT_HIGH_PC, DW_FORM_DATA8);
        a = ints(a, DW_AT_EXTERNAL, DW_FORM_FLAG);
        a = ints(a, DW_AT_ARTIFICIAL, DW_FORM_FLAG);
        a = ints(a, DW_AT_FRAME_BASE, DW_FORM_EXPRLOC);
        def(ref b, AB_SUB + 2 * nd, DW_TAG_SUBPROGRAM, DW_CHILDREN_YES, a);
        def(ref b, AB_SUB + 2 * nd + 1, DW_TAG_SUBPROGRAM, DW_CHILDREN_NO, a);
        nd += 1;
    }
    var param = 0;
    while param < 2 {
        var lk = 0;
        while lk < 3 {
            nd = 0;
            while nd < 2 {
                var a = ints(List<int>(), DW_AT_NAME, DW_FORM_STRING);
                if nd == 0 {
                    a = ints(a, DW_AT_DECL_FILE, DW_FORM_UDATA);
                    a = ints(a, DW_AT_DECL_LINE, DW_FORM_UDATA);
                }
                a = ints(a, DW_AT_TYPE, DW_FORM_REF4);
                if lk == 1 { a = ints(a, DW_AT_LOCATION, DW_FORM_EXPRLOC); }
                if lk == 2 { a = ints(a, DW_AT_LOCATION, DW_FORM_SEC_OFFSET); }
                var tag = DW_TAG_VARIABLE;
                if param == 1 { tag = DW_TAG_FORMAL_PARAM; }
                def(ref b, varCode(param == 1, lk, nd == 1), tag, DW_CHILDREN_NO, a);
                nd += 1;
            }
            lk += 1;
        }
        param += 1;
    }
    def(ref b, AB_BASE, DW_TAG_BASE_TYPE, DW_CHILDREN_NO, ints(ints(ints(List<int>(), DW_AT_NAME, DW_FORM_STRING), DW_AT_ENCODING, DW_FORM_DATA1), DW_AT_BYTE_SIZE, DW_FORM_UDATA));
    def(ref b, AB_PTR, DW_TAG_POINTER_TYPE, DW_CHILDREN_NO, ints(ints(List<int>(), DW_AT_BYTE_SIZE, DW_FORM_UDATA), DW_AT_TYPE, DW_FORM_REF4));
    def(ref b, AB_PTR_VOID, DW_TAG_POINTER_TYPE, DW_CHILDREN_NO, ints(List<int>(), DW_AT_BYTE_SIZE, DW_FORM_UDATA));
    def(ref b, AB_STRUCT, DW_TAG_STRUCT_TYPE, DW_CHILDREN_YES, ints(ints(List<int>(), DW_AT_NAME, DW_FORM_STRING), DW_AT_BYTE_SIZE, DW_FORM_UDATA));
    def(ref b, AB_STRUCT_OPAQUE, DW_TAG_STRUCT_TYPE, DW_CHILDREN_NO, ints(ints(List<int>(), DW_AT_NAME, DW_FORM_STRING), DW_AT_BYTE_SIZE, DW_FORM_UDATA));
    def(ref b, AB_MEMBER, DW_TAG_MEMBER, DW_CHILDREN_NO, ints(ints(ints(List<int>(), DW_AT_NAME, DW_FORM_STRING), DW_AT_TYPE, DW_FORM_REF4), DW_AT_DATA_MEMBER_LOC, DW_FORM_UDATA));
    def(ref b, AB_ARRAY, DW_TAG_ARRAY_TYPE, DW_CHILDREN_YES, ints(List<int>(), DW_AT_TYPE, DW_FORM_REF4));
    def(ref b, AB_SUBRANGE, DW_TAG_SUBRANGE_TYPE, DW_CHILDREN_NO, ints(ints(List<int>(), DW_AT_TYPE, DW_FORM_REF4), DW_AT_COUNT, DW_FORM_UDATA));
    ref b.u8(0);
    b.b
}

// varCode is the abbreviation of a variable DIE: a parameter or not; no
// location (0), one expression (1) or a location list (2); without a
// declaration's file and line.
fn varCode(bool param, int lk, bool noDecl) : int {
    var c = AB_VAR + lk * 2;
    if param { c += 6; }
    if noDecl { c += 1; }
    c
}

// dwarfReg maps the backend's register numbers to DWARF's.
fn dwarfReg(int arch, int r) : int {
    if arch == dbg.ARM64 {
        if r >= 32 { return 64 + r - 32; }
        return r;
    }
    if r >= 16 { return 17 + r - 16; }
    let m = [0, 2, 1, 3, 7, 6, 4, 5, 8, 9, 10, 11, 12, 13, 14, 15];
    m[r]
}

// expr encodes a location as a DWARF expression.
fn expr(int arch, view dbg.Loc l) : List<u8> {
    var b = newBuf();
    if l.kind == dbg.LOC_REG {
        let r = dwarfReg(arch, l.reg);
        if r < 32 {
            ref b.u8(DW_OP_REG0 + r);
        } else {
            ref b.u8(DW_OP_REGX);
            ref b.uleb(r);
        }
    } else if l.kind == dbg.LOC_MEM || l.kind == dbg.LOC_DEREF {
        let r = dwarfReg(arch, l.reg);
        if r < 32 {
            ref b.u8(DW_OP_BREG0 + r);
        } else {
            ref b.u8(DW_OP_BREGX);
            ref b.uleb(r);
        }
        ref b.sleb(l.off);
        if l.kind == dbg.LOC_DEREF { ref b.u8(DW_OP_DEREF); }
    } else if l.kind == dbg.LOC_CONST {
        // the value's bytes (a float constant is its bits, not a number)
        var n = l.size;
        if n <= 0 || n > 8 { n = 8; }
        ref b.u8(DW_OP_IMPLICIT_VALUE);
        ref b.uleb(n);
        var i = 0;
        while i < n {
            ref b.u8(l.konst >> (8 * i));
            i += 1;
        }
    }
    b.b
}

// frameBase is the subprogram's DW_AT_frame_base: the frame pointer.
fn frameBase(int arch) : List<u8> {
    var b = List<u8>();
    if arch == dbg.ARM64 { ref b.push(u8(DW_OP_REG0 + 29)); } else { ref b.push(u8(DW_OP_REG0 + 6)); }
    b
}

// Sections are named debug sections.
struct Sections {
    List<str> names;
    List<List<u8>> data;
}

// DWARF returns the DWARF sections for a program whose code starts at
// address base.
fn DWARF(ref dbg.Info info, int base) : Sections {
    var fDir = List<int>();
    var dirs = List<str>();
    let fNames = splitFiles(info.files, ref fDir, ref dirs);
    let line = lineProgram(info, base, fNames, fDir, dirs);

    var loc = newBuf();
    var d = newBuf();
    ref d.u32(0);
    ref d.u16(4);
    ref d.u32(0);
    ref d.u8(8);
    ref d.uleb(AB_CU);
    ref d.str(info.producer);
    ref d.u16(DW_LANG_C99);
    ref d.str(info.name);
    ref d.str(info.compDir);
    ref d.u64(base);
    ref d.u64(info.codeSize);
    ref d.u32(0);

    var types = TypeTable { order: List<int>(), index: util.IntMap.new(), fixAt: List<int>(), fixT: List<int>(), unknown: -1, indexT: -1 };
    let fb = frameBase(info.arch);
    var i = 0;
    while i < info.funcs.len() {
        let f = info.funcs[i];
        i += 1;
        var code = AB_SUB;
        if f.vars.len() == 0 { code += 1; }
        if f.file == 0 { code += 2; }
        ref d.uleb(code);
        ref d.str(f.name);
        if f.file != 0 {
            ref d.uleb(f.file);
            ref d.uleb(f.line);
        }
        ref d.u64(base + f.lo);
        ref d.u64(f.hi - f.lo);
        ref d.flag(f.external);
        ref d.flag(f.artificial);
        ref d.uleb(fb.len());
        ref d.bytes(fb);
        if f.vars.len() == 0 { continue; }
        for v in f.vars {
            var lk = 2;
            if v.locs.len() == 0 { lk = 0; } else if dbg.wholeFunc(v.locs) { lk = 1; }
            ref d.uleb(varCode(v.param > 0, lk, v.file == 0));
            ref d.str(v.name);
            if v.file != 0 {
                ref d.uleb(v.file);
                ref d.uleb(v.line);
            }
            typeRef(ref types, ref info.types, ref d, v.typ);
            if v.locs.len() == 0 {
            } else if dbg.wholeFunc(v.locs) {
                let e = expr(info.arch, v.locs[0]);
                ref d.uleb(e.len());
                ref d.bytes(e);
            } else {
                ref d.u32(loc.b.len());
                for l in v.locs {
                    // offsets from the unit's base address (its low_pc)
                    ref loc.u64(l.lo);
                    ref loc.u64(l.hi);
                    let e = expr(info.arch, l);
                    ref loc.u16(e.len());
                    ref loc.bytes(e);
                }
                ref loc.u64(0);
                ref loc.u64(0);
            }
        }
        ref d.u8(0);
    }
    typeEmit(ref types, ref info.types, ref d);
    ref d.u8(0);
    ref d.put32(0, d.b.len() - 4);

    var ar = newBuf();
    ref ar.u32(0);
    ref ar.u16(2);
    ref ar.u32(0);
    ref ar.u8(8);
    ref ar.u8(0);
    ref ar.u32(0);
    ref ar.u64(base);
    ref ar.u64(info.codeSize);
    ref ar.u64(0);
    ref ar.u64(0);
    ref ar.put32(0, ar.b.len() - 4);

    var s = Sections { names: List<str>(), data: List<List<u8>>() };
    ref s.names.push(".debug_abbrev");
    ref s.data.push(abbrevs());
    ref s.names.push(".debug_info");
    ref s.data.push(d.b);
    ref s.names.push(".debug_line");
    ref s.data.push(line);
    ref s.names.push(".debug_aranges");
    ref s.data.push(ar.b);
    if loc.b.len() > 0 {
        ref s.names.push(".debug_loc");
        ref s.data.push(loc.b);
    }
    s
}

// splitFiles names each file for the line table: absolute names by their
// directory (fDir, an index into dirs from 1) and base name, relative ones
// as they are.
fn splitFiles(view List<str> names, ref List<int> fDir, ref List<str> dirs) : List<str> {
    var out = List<str>();
    var dirIdx = util.StrMap.new();
    for n0 in names {
        // backslashes become slashes
        var sb = StrBuf.new();
        var i = 0;
        while i < n0.len() {
            let c = n0.byteAt(i);
            if c == 92 { ref sb.writeByte(u8(47)); } else { ref sb.writeByte(c); }
            i += 1;
        }
        let n = sb.str();
        var dir = 0;
        var base = n;
        if (n.len() > 0 && n.byteAt(0) == 47) || (n.len() > 2 && n.byteAt(1) == 58) {
            var k = n.len() - 1;
            while k >= 0 && n.byteAt(k) != 47 { k -= 1; }
            var dname = n.sub(0, k + 1);
            let b = n.sub(k + 1, n.len());
            if dname.len() > 0 && dname.byteAt(dname.len() - 1) == 47 { dname = dname.sub(0, dname.len() - 1); }
            if dname == "" { dname = "/"; }
            var di = dirIdx.get(dname);
            if di < 0 {
                ref dirs.push(dname);
                di = dirs.len();
                ref dirIdx.put(dname, di);
            }
            dir = di;
            base = b;
        }
        ref out.push(base);
        ref fDir.push(dir);
    }
    out
}

// Rows is a list of line table rows.
struct Rows {
    List<int> addr;
    List<int> file;
    List<int> line;
    List<int> col;
}

fn pushRow(ref Rows r, int addr, int file, int line, int col) {
    ref r.addr.push(addr);
    ref r.file.push(file);
    ref r.line.push(line);
    ref r.col.push(col);
}

// sortedRows returns the rows of all functions in address order. Each
// function starts with a row (its declaration's line, or line 0 for code
// without one) so that no code inherits the previous function's line.
fn sortedRows(view dbg.Info info) : Rows {
    var out = Rows { addr: List<int>(), file: List<int>(), line: List<int>(), col: List<int>() };
    for f in info.funcs {
        if f.lAddr.len() == 0 || eval.ugt(f.lAddr[0], f.lo) { pushRow(ref out, f.lo, f.file, f.line, 0); }
        var i = 0;
        while i < f.lAddr.len() {
            let a = f.lAddr[i];
            if eval.ult(a, f.lo) || eval.uge(a, f.hi) {
                i += 1;
                continue;
            }
            let n = out.addr.len();
            if n > 0 && out.addr[n - 1] == a {
                // nothing between: the later row wins
                out.file[n - 1] = f.lFile[i];
                out.line[n - 1] = f.lLine[i];
                out.col[n - 1] = f.lCol[i];
                i += 1;
                continue;
            }
            pushRow(ref out, a, f.lFile[i], f.lLine[i], f.lCol[i]);
            i += 1;
        }
    }
    // functions are laid out in order; keep the table monotonic anyway
    var i = 1;
    while i < out.addr.len() {
        if eval.ult(out.addr[i], out.addr[i - 1]) { out.addr[i] = out.addr[i - 1]; }
        i += 1;
    }
    out
}

// lineProgram builds .debug_line: one sequence over all the code.
fn lineProgram(view dbg.Info info, int base, view List<str> fNames, view List<int> fDir, view List<str> dirs) : List<u8> {
    var b = newBuf();
    ref b.u32(0);
    ref b.u16(4);
    ref b.u32(0);
    let hdrStart = b.b.len();
    ref b.u8(1);
    ref b.u8(1);
    ref b.u8(1);
    ref b.u8(251);
    ref b.u8(14);
    ref b.u8(LINE_OPCODE_BASE);
    for x in [0, 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1] { ref b.u8(x); }
    for d in dirs { ref b.str(d); }
    ref b.u8(0);
    var i = 0;
    while i < fNames.len() {
        ref b.str(fNames[i]);
        ref b.uleb(fDir[i]);
        ref b.uleb(0);
        ref b.uleb(0);
        i += 1;
    }
    ref b.u8(0);
    ref b.put32(6, b.b.len() - hdrStart);

    ref b.u8(0);
    ref b.uleb(9);
    ref b.u8(DW_LNE_SET_ADDRESS);
    ref b.u64(base);
    var addr = 0;
    var file = 1;
    var line = 1;
    var col = 0;
    let rows = sortedRows(info);
    i = 0;
    while i < rows.addr.len() {
        let la = rows.addr[i];
        if eval.ugt(la, addr) {
            ref b.u8(DW_LNS_ADVANCE_PC);
            ref b.uleb(la - addr);
            addr = la;
        }
        if rows.file[i] != file && rows.file[i] > 0 {
            ref b.u8(DW_LNS_SET_FILE);
            ref b.uleb(rows.file[i]);
            file = rows.file[i];
        }
        if rows.line[i] != line {
            ref b.u8(DW_LNS_ADVANCE_LINE);
            ref b.sleb(rows.line[i] - line);
            line = rows.line[i];
        }
        if rows.col[i] != col {
            ref b.u8(DW_LNS_SET_COLUMN);
            ref b.uleb(rows.col[i]);
            col = rows.col[i];
        }
        ref b.u8(DW_LNS_COPY);
        i += 1;
    }
    if eval.ugt(info.codeSize, addr) {
        ref b.u8(DW_LNS_ADVANCE_PC);
        ref b.uleb(info.codeSize - addr);
    }
    ref b.u8(0);
    ref b.uleb(1);
    ref b.u8(DW_LNE_END_SEQUENCE);
    ref b.put32(0, b.b.len() - 4);
    b.b
}

// TypeTable emits the type DIEs after the subprograms, patching the
// references to them. unknown and indexT are Go's unknownType and
// indexType, added to the type table when first used.
struct TypeTable {
    List<int> order;
    util.IntMap index;
    List<int> fixAt;
    List<int> fixT;
    int unknown;
    int indexT;
}

fn typeRef(ref TypeTable tt, ref ir.DbgTypes ts, ref Buf d, int t0) {
    var t = t0;
    if t < 0 {
        if tt.unknown < 0 { tt.unknown = ref ts.add(ir.DBG_STRUCT, "?", 0, -1, 0); }
        t = tt.unknown;
    }
    if tt.index.get(t) < 0 {
        ref tt.index.put(t, 1);
        ref tt.order.push(t);
    }
    ref tt.fixAt.push(d.b.len());
    ref tt.fixT.push(t);
    ref d.u32(0);
}

fn typeEmit(ref TypeTable tt, ref ir.DbgTypes ts, ref Buf d) {
    var off = util.IntMap.new();
    var i = 0;
    while i < tt.order.len() {
        // order grows as members refer to more types
        let t = tt.order[i];
        i += 1;
        ref off.put(t, d.b.len());
        let k = ts.kind[t];
        if k == ir.DBG_POINTER {
            if ts.elem[t] < 0 {
                ref d.uleb(AB_PTR_VOID);
                ref d.uleb(8);
                continue;
            }
            ref d.uleb(AB_PTR);
            ref d.uleb(8);
            typeRef(ref tt, ref ts, ref d, ts.elem[t]);
        } else if k == ir.DBG_STRUCT {
            if ts.fName[t].len() == 0 {
                ref d.uleb(AB_STRUCT_OPAQUE);
                ref d.str(ts.name[t]);
                ref d.uleb(ts.size[t]);
                continue;
            }
            ref d.uleb(AB_STRUCT);
            ref d.str(ts.name[t]);
            ref d.uleb(ts.size[t]);
            var j = 0;
            while j < ts.fName[t].len() {
                ref d.uleb(AB_MEMBER);
                ref d.str(ts.fName[t][j]);
                typeRef(ref tt, ref ts, ref d, ts.fType[t][j]);
                ref d.uleb(ts.fOff[t][j]);
                j += 1;
            }
            ref d.u8(0);
        } else if k == ir.DBG_ARRAY {
            ref d.uleb(AB_ARRAY);
            typeRef(ref tt, ref ts, ref d, ts.elem[t]);
            ref d.uleb(AB_SUBRANGE);
            if tt.indexT < 0 { tt.indexT = ref ts.add(ir.DBG_UNSIGNED, "__index", 8, -1, 0); }
            typeRef(ref tt, ref ts, ref d, tt.indexT);
            ref d.uleb(ts.len[t]);
            ref d.u8(0);
        } else {
            ref d.uleb(AB_BASE);
            ref d.str(ts.name[t]);
            var enc = 0;
            if k == ir.DBG_SIGNED { enc = DW_ATE_SIGNED; }
            else if k == ir.DBG_UNSIGNED { enc = DW_ATE_UNSIGNED; }
            else if k == ir.DBG_BOOL { enc = DW_ATE_BOOLEAN; }
            else if k == ir.DBG_FLOAT { enc = DW_ATE_FLOAT; }
            else if k == ir.DBG_CHAR { enc = DW_ATE_UTF; }
            ref d.u8(enc);
            ref d.uleb(ts.size[t]);
        }
    }
    i = 0;
    while i < tt.fixAt.len() {
        ref d.put32(tt.fixAt[i], off.get(tt.fixT[i]));
        i += 1;
    }
}
