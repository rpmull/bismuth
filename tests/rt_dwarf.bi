// rt_dwarf: a DWARF reader for the debug information tests (what Go's
// debug/dwarf gave the Go harness): the compile units' line tables and
// the subprograms and variables of .debug_info (DWARF 2 to 5 units, line
// tables of versions 2 to 4, as bic writes version 4).

import rt_bin;

// Dwarf holds the sections the reader uses.
struct Dwarf {
    List<u8> info = [];
    List<u8> abbrev = [];
    List<u8> line = [];
    List<u8> strs = [];
    List<u8> lineStrs = [];
}

// Row is a line table row: the address, the line and the file's name.
struct Row {
    int addr;
    int line;
    str file;
    bool endSeq;
}

// Die is an entry of .debug_info with the attributes the tests look at.
struct Die {
    int tag;
    int depth;
    str name = "";
    int lowpc = 0;
    int highpc = 0;
    bool highIsOffset = false;
    bool hasHigh = false;
    bool hasLocation = false;
    int stmtList = -1;
    str compDir = "";
}

struct Attr {
    int at;
    int form;
    int implicit;
}

struct Abbrev {
    int code;
    int tag;
    bool children;
    List<Attr> attrs = [];
}

const TAG_COMPILE_UNIT = 0x11;
const TAG_SUBPROGRAM = 0x2e;
const TAG_VARIABLE = 0x34;
const TAG_FORMAL_PARAMETER = 0x05;
const AT_NAME = 0x03;
const AT_LOCATION = 0x02;
const AT_LOW_PC = 0x11;
const AT_HIGH_PC = 0x12;
const AT_STMT_LIST = 0x10;
const AT_COMP_DIR = 0x1b;

// Rd reads a section front to back.
struct Rd {
    int pos = 0;
    int end = 0;
    bool bad = false;

    fn u8at(ref self, view List<u8> b) : int {
        if self.pos >= self.end || self.pos >= b.len() {
            self.bad = true;
            return 0;
        }
        self.pos += 1;
        int(b[self.pos - 1])
    }
    fn u16at(ref self, view List<u8> b) : int {
        let v = rt_bin.le16(b, self.pos);
        self.pos += 2;
        if self.pos > self.end { self.bad = true; }
        v
    }
    fn u32at(ref self, view List<u8> b) : int {
        let v = rt_bin.le32(b, self.pos);
        self.pos += 4;
        if self.pos > self.end { self.bad = true; }
        v
    }
    fn u64at(ref self, view List<u8> b) : int {
        let v = rt_bin.le64(b, self.pos);
        self.pos += 8;
        if self.pos > self.end { self.bad = true; }
        v
    }
    fn sized(ref self, view List<u8> b, int n) : int {
        if n == 1 { return ref self.u8at(b); }
        if n == 2 { return ref self.u16at(b); }
        if n == 4 { return ref self.u32at(b); }
        ref self.u64at(b)
    }
    fn uleb(ref self, view List<u8> b) : int {
        var v = 0;
        var shift = 0;
        loop {
            let x = ref self.u8at(b);
            if shift < 64 { v = v | ((x & 0x7f) << shift); }
            shift += 7;
            if x & 0x80 == 0 || self.bad { break; }
        }
        v
    }
    fn sleb(ref self, view List<u8> b) : int {
        var v = 0;
        var shift = 0;
        var x = 0;
        loop {
            x = ref self.u8at(b);
            if shift < 64 { v = v | ((x & 0x7f) << shift); }
            shift += 7;
            if x & 0x80 == 0 || self.bad { break; }
        }
        if shift < 64 && x & 0x40 != 0 { v = v | (-1 << shift); }
        v
    }
    fn cstr(ref self, view List<u8> b) : str {
        let s = rt_bin.cstrAt(b, self.pos);
        self.pos += s.len() + 1;
        if self.pos > self.end { self.bad = true; }
        s
    }
    fn skip(ref self, int n) {
        self.pos += n;
        if self.pos > self.end { self.bad = true; }
    }
}

fn rd(int pos, int end) : Rd { Rd { pos: pos, end: end } }

// abbrevs reads the abbreviation table at off.
fn abbrevs(view List<u8> b, int off) : List<Abbrev> {
    var out = List<Abbrev>();
    var r = rd(off, b.len());
    loop {
        let code = ref r.uleb(b);
        if code == 0 || r.bad { break; }
        var a = Abbrev { code: code, tag: 0, children: false };
        a.tag = ref r.uleb(b);
        let ch = ref r.u8at(b);
        a.children = ch != 0;
        loop {
            let at = ref r.uleb(b);
            let form = ref r.uleb(b);
            if at == 0 && form == 0 || r.bad { break; }
            var imp = 0;
            if form == 0x21 { imp = ref r.sleb(b); }
            ref a.attrs.push(Attr { at: at, form: form, implicit: imp });
        }
        ref out.push(a);
    }
    out
}

fn findAbbrev(view List<Abbrev> l, int code) : int {
    if code - 1 < l.len() && code >= 1 && l[code - 1].code == code { return code - 1; }
    for i in 0..l.len() {
        if l[i].code == code { return i; }
    }
    -1
}

// AttrVal is one attribute's value: a number, a string or a block.
struct AttrVal {
    int num = 0;
    str s = "";
    bool isStr = false;
    bool isConst = false;
    bool isAddr = false;
}

// readForm reads one attribute value; err is set for a form it can't read.
fn readForm(view Dwarf d, ref Rd r, int form, int addrSize, int offSize, int version, int implicit, ref str err) : AttrVal {
    let b = d.info;
    var v = AttrVal {};
    if form == 0x01 { v.num = ref r.sized(b, addrSize); v.isAddr = true; }
    else if form == 0x03 {
        let n = ref r.u16at(b);
        ref r.skip(n);
    }
    else if form == 0x04 {
        let n = ref r.u32at(b);
        ref r.skip(n);
    }
    else if form == 0x05 { v.num = ref r.u16at(b); v.isConst = true; }
    else if form == 0x06 { v.num = ref r.u32at(b); v.isConst = true; }
    else if form == 0x07 { v.num = ref r.u64at(b); v.isConst = true; }
    else if form == 0x08 { v.s = ref r.cstr(b); v.isStr = true; }
    else if form == 0x09 || form == 0x18 {
        let n = ref r.uleb(b);
        ref r.skip(n);
    }
    else if form == 0x0a {
        let n = ref r.u8at(b);
        ref r.skip(n);
    }
    else if form == 0x0b { v.num = ref r.u8at(b); v.isConst = true; }
    else if form == 0x0c { v.num = ref r.u8at(b); }
    else if form == 0x0d { v.num = ref r.sleb(b); v.isConst = true; }
    else if form == 0x0e {
        let o = ref r.sized(b, offSize);
        v.s = rt_bin.cstrAt(d.strs, o);
        v.isStr = true;
    }
    else if form == 0x1f {
        let o = ref r.sized(b, offSize);
        v.s = rt_bin.cstrAt(d.lineStrs, o);
        v.isStr = true;
    }
    else if form == 0x0f { v.num = ref r.uleb(b); v.isConst = true; }
    else if form == 0x10 { v.num = ref r.sized(b, version <= 2 ? addrSize : offSize); }
    else if form == 0x11 { v.num = ref r.u8at(b); }
    else if form == 0x12 { v.num = ref r.u16at(b); }
    else if form == 0x13 { v.num = ref r.u32at(b); }
    else if form == 0x14 { v.num = ref r.u64at(b); }
    else if form == 0x15 { v.num = ref r.uleb(b); }
    else if form == 0x16 {
        let f = ref r.uleb(b);
        return readForm(d, ref r, f, addrSize, offSize, version, implicit, ref err);
    }
    else if form == 0x17 { v.num = ref r.sized(b, offSize); }
    else if form == 0x19 { v.num = 1; }
    else if form == 0x1a || form == 0x1b || form == 0x22 || form == 0x23 { v.num = ref r.uleb(b); }
    else if form == 0x1c { v.num = ref r.u32at(b); }
    else if form == 0x1d { v.num = ref r.sized(b, offSize); }
    else if form == 0x1e { ref r.skip(16); }
    else if form == 0x20 || form == 0x24 { v.num = ref r.u64at(b); }
    else if form == 0x21 { v.num = implicit; v.isConst = true; }
    else if form >= 0x25 && form <= 0x28 { v.num = ref r.sized(b, form == 0x27 ? 3 : (form == 0x28 ? 4 : form - 0x24)); }
    else if form >= 0x29 && form <= 0x2c { v.num = ref r.sized(b, form == 0x2b ? 3 : (form == 0x2c ? 4 : form - 0x28)); }
    else { err = "unknown attribute form {form}"; }
    v
}

// Info is .debug_info read in order: every entry, top-level ones (the
// compile units) at depth 0.
struct Info {
    str err = "";
    List<Die> dies = [];
}

fn readInfo(view Dwarf d) : Info {
    var out = Info {};
    let b = d.info;
    var unit = 0;
    while unit < b.len() {
        var r = rd(unit, b.len());
        var length = ref r.u32at(b);
        var offSize = 4;
        if length == 0xffffffff {
            length = ref r.u64at(b);
            offSize = 8;
        }
        let end = r.pos + length;
        r.end = end;
        let version = ref r.u16at(b);
        var addrSize = 8;
        var abbrevOff = 0;
        if version >= 5 {
            let unitType = ref r.u8at(b);
            addrSize = ref r.u8at(b);
            abbrevOff = ref r.sized(b, offSize);
            if unitType == 2 || unitType == 6 { ref r.skip(8 + offSize); }   // type units
            else if unitType == 4 || unitType == 5 { ref r.skip(8); }        // skeleton, split
        } else {
            abbrevOff = ref r.sized(b, offSize);
            addrSize = ref r.u8at(b);
        }
        if version < 2 || version > 5 {
            out.err = "unit at {unit}: unsupported DWARF version {version}";
            return out;
        }
        let abs = abbrevs(d.abbrev, abbrevOff);
        var depth = 0;
        while r.pos < end && !r.bad {
            let code = ref r.uleb(b);
            if code == 0 {
                depth -= 1;
                if depth <= 0 { depth = 0; }
                continue;
            }
            let ai = findAbbrev(abs, code);
            if ai < 0 {
                out.err = "unit at {unit}: no abbreviation {code}";
                return out;
            }
            var die = Die { tag: abs[ai].tag, depth: depth };
            for a in abs[ai].attrs {
                var err = "";
                let v = readForm(d, ref r, a.form, addrSize, offSize, version, a.implicit, ref err);
                if err != "" {
                    out.err = "unit at {unit}: {err}";
                    return out;
                }
                if a.at == AT_NAME && v.isStr { die.name = v.s; }
                else if a.at == AT_LOW_PC { die.lowpc = v.num; }
                else if a.at == AT_HIGH_PC {
                    die.highpc = v.num;
                    die.hasHigh = true;
                    die.highIsOffset = v.isConst;
                }
                else if a.at == AT_LOCATION { die.hasLocation = true; }
                else if a.at == AT_STMT_LIST { die.stmtList = v.num; }
                else if a.at == AT_COMP_DIR && v.isStr { die.compDir = v.s; }
            }
            ref out.dies.push(die);
            if abs[ai].children { depth += 1; }
        }
        if r.bad {
            out.err = "unit at {unit}: truncated";
            return out;
        }
        unit = end;
    }
    out
}

// Lines is a compile unit's line table.
struct Lines {
    str err = "";
    List<Row> rows = [];
}

// readLines decodes the line program at off (DWARF 2 to 4).
fn readLines(view Dwarf d, int off, str compDir) : Lines {
    var out = Lines {};
    let b = d.line;
    var r = rd(off, b.len());
    var length = ref r.u32at(b);
    var offSize = 4;
    if length == 0xffffffff {
        length = ref r.u64at(b);
        offSize = 8;
    }
    let end = r.pos + length;
    r.end = end;
    let version = ref r.u16at(b);
    if version < 2 || version > 4 {
        out.err = "line table at {off}: unsupported version {version}";
        return out;
    }
    let headerLen = ref r.sized(b, offSize);
    let progStart = r.pos + headerLen;
    let minInst = ref r.u8at(b);
    if version >= 4 { ref r.u8at(b); }   // maximum operations per instruction
    let defaultStmt = ref r.u8at(b);
    var lineBase = ref r.u8at(b);
    if lineBase >= 128 { lineBase -= 256; }
    let lineRange = ref r.u8at(b);
    let opBase = ref r.u8at(b);
    var lens = List<int>();
    for i in 1..opBase {
        let n = ref r.u8at(b);
        ref lens.push(n);
    }
    var dirs = List<str>();
    ref dirs.push(compDir);
    loop {
        let s = ref r.cstr(b);
        if s == "" || r.bad { break; }
        ref dirs.push(s);
    }
    var files = List<str>();
    loop {
        let s = ref r.cstr(b);
        if s == "" || r.bad { break; }
        let dir = ref r.uleb(b);
        ref r.uleb(b);
        ref r.uleb(b);
        ref files.push(joinPath(dir < dirs.len() ? dirs[dir] : "", s));
    }
    if r.bad || lineRange == 0 {
        out.err = "line table at {off}: bad header";
        return out;
    }
    r.pos = progStart;
    var addr = 0;
    var file = 1;
    var line = 1;
    while r.pos < end && !r.bad {
        let op = ref r.u8at(b);
        if op >= opBase {
            let adj = op - opBase;
            addr += (adj / lineRange) * minInst;
            line += lineBase + adj % lineRange;
            ref out.rows.push(row(addr, line, file, files, false));
        } else if op == 0 {
            let n = ref r.uleb(b);
            let next = r.pos + n;
            let sub = ref r.u8at(b);
            if sub == 1 {
                ref out.rows.push(row(addr, line, file, files, true));
                addr = 0;
                file = 1;
                line = 1;
            } else if sub == 2 {
                addr = ref r.sized(b, n - 1);
            } else if sub == 3 {
                let s = ref r.cstr(b);
                let dir = ref r.uleb(b);
                ref files.push(joinPath(dir < dirs.len() ? dirs[dir] : "", s));
            }
            r.pos = next;
        } else if op == 1 {
            ref out.rows.push(row(addr, line, file, files, false));
        } else if op == 2 {
            let n = ref r.uleb(b);
            addr += n * minInst;
        } else if op == 3 {
            let n = ref r.sleb(b);
            line += n;
        } else if op == 4 {
            file = ref r.uleb(b);
        } else if op == 5 {
            ref r.uleb(b);
        } else if op == 8 {
            addr += ((255 - opBase) / lineRange) * minInst;
        } else if op == 9 {
            let n = ref r.u16at(b);
            addr += n;
        } else if op == 6 || op == 7 || op == 10 || op == 11 {
        } else {
            for k in 0..lens[op - 1] { ref r.uleb(b); }
        }
    }
    if defaultStmt < 0 { out.err = "impossible"; }
    out
}

fn row(int addr, int line, int file, view List<str> files, bool endSeq) : Row {
    Row { addr: addr, line: line, file: file >= 1 && file <= files.len() ? files[file - 1] : "", endSeq: endSeq }
}

fn joinPath(view str dir, view str name) : str {
    if dir == "" || name.startsWith("/") { return name; }
    if dir.endsWith("/") { return dir.concat(name); }
    "{dir}/{name}"
}
