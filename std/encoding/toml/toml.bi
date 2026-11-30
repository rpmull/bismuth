// toml: TOML 1.0 documents. parse reads one into a tree of Values; encode
// writes a tree back as TOML.
//
//   let doc = toml.parse(text)?;
//   let port = doc.at("server.port")?.asInt() ?? 8080;
//   for k, v in doc { print("{k} = {v}"); }
//
// Tables and arrays are handles: copying one shares it, as copying a
// Shared does, so walking a tree copies no data. Use deepCopy() for a copy.

import std.time;

enum TomlError {
    Syntax(int line, int col, str why),
}

impl TomlError {
    // message is "line:col: why".
    fn message(view self) : str {
        match self {
            Syntax(l, c, w) => "{l}:{c}: {w}",
        }
    }
}

// ---------------------------------------------------------------- values

enum DateKind { OffsetDateTime, LocalDateTime, LocalDate, LocalTime }

// DateTime is any of TOML's four date and time values, on std.time's
// Date and Time; kind says which parts mean something. offset is in
// seconds east of UTC, as in std.time. A second of 60 (a leap second)
// is kept as written.
struct DateTime {
    DateKind kind;
    time.Date date = time.Date { year: 0 };
    time.Time time = time.Time {};
    int offset = 0;

    fn hasDate(view self) : bool { self.kind != DateKind.LocalTime }
    fn hasTime(view self) : bool { self.kind != DateKind.LocalDate }

    // local is the date and time without the offset.
    fn local(view self) : time.DateTime { time.DateTime { date: self.date, time: self.time } }

    // instant is the moment an offset date-time names.
    fn instant(view self) : time.Timestamp? {
        if self.kind != DateKind.OffsetDateTime { return null; }
        self.local().withOffset(self.offset)
    }

    // format writes RFC 3339, as TOML does.
    fn format(view self, ref StrBuf b, str spec) {
        if self.hasDate() {
            ref b.write("{self.date}");
            if self.hasTime() { ref b.writeByte(84); }
        }
        if self.hasTime() { ref b.write("{self.time}"); }
        if self.kind == DateKind.OffsetDateTime {
            if self.offset == 0 {
                ref b.writeByte(90);
            } else {
                let o = (self.offset < 0 ? -self.offset : self.offset) / 60;
                ref b.write("{self.offset < 0 ? "-" : "+"}{o / 60:02}:{o % 60:02}");
            }
        }
    }
}

enum Value {
    String(str s),
    Integer(int i),
    Float(f64 f),
    Boolean(bool b),
    DateTime(DateTime d),
    Array(Array a),
    Table(Table t),
}

impl Value {
    fn asStr(view self) : str? { match self { String(s) => s, _ => null } }
    fn asInt(view self) : int? { match self { Integer(i) => i, _ => null } }
    // asFloat reads integers too.
    fn asFloat(view self) : f64? {
        match self {
            Float(f) => f,
            Integer(i) => f64(i),
            _ => null,
        }
    }
    fn asBool(view self) : bool? { match self { Boolean(b) => b, _ => null } }
    fn asDateTime(view self) : DateTime? { match self { DateTime(d) => d, _ => null } }
    fn asArray(view self) : Array? { match self { Array(a) => a, _ => null } }
    fn asTable(view self) : Table? { match self { Table(t) => t, _ => null } }

    // get looks key up when this is a table.
    fn get(view self, view str key) : Value? {
        match self {
            Table(t) => t.get(key),
            _ => null,
        }
    }

    // typeName is "string", "integer", "float", "bool", "datetime" (or
    // "datetime-local", "date-local", "time-local"), "array" or "table".
    fn typeName(view self) : str {
        match self {
            String(s) => "string",
            Integer(i) => "integer",
            Float(f) => "float",
            Boolean(b) => "bool",
            DateTime(d) => match d.kind {
                OffsetDateTime => "datetime",
                LocalDateTime => "datetime-local",
                LocalDate => "date-local",
                LocalTime => "time-local",
            },
            Array(a) => "array",
            Table(t) => "table",
        }
    }

    // equals compares values deeply; nan equals nan.
    fn equals(view self, view Value o) : bool {
        match self {
            String(s) => match o { String(t) => s == t, _ => false },
            Integer(i) => match o { Integer(j) => i == j, _ => false },
            Float(f) => match o {
                Float(g) => f == g || (f != f && g != g),
                _ => false,
            },
            Boolean(b) => match o { Boolean(c) => b == c, _ => false },
            DateTime(d) => match o { DateTime(e) => d == e, _ => false },
            Array(a) => match o { Array(c) => a.equals(c), _ => false },
            Table(t) => match o { Table(u) => t.equals(u), _ => false },
        }
    }

    // deepCopy copies tables and arrays too, where a copy shares them.
    fn deepCopy(view self) : Value {
        match self {
            Array(a) => Value.Array(a.deepCopy()),
            Table(t) => Value.Table(t.deepCopy()),
            _ => self,
        }
    }

    // str is the value as TOML writes it inline: "x", 1.5, [1, 2], { a = 1 }.
    fn str(view self) : str {
        var b = StrBuf.new();
        writeValue(ref b, self);
        ref b.take()
    }
}

// How a table came to be, which decides what may still add to it.
const IMPLICIT = 0;   // named on the way to a [header]: [a] may still define it
const DEFINED = 1;    // a [header], [[header]] or built by hand
const DOTTED = 2;     // made by dotted keys: only more dotted keys extend it
const INLINE = 3;     // an inline table: closed

struct TableData {
    List<str> keys;
    List<Value> vals;
    Map<str, int> index;
    int how;
}

// Table maps keys to values in the order they were added.
struct Table {
    priv Shared<TableData> d;
}

fn newTable(int how) : Table {
    Table { d: new TableData { keys: List<str>(), vals: List<Value>(), index: Map<str, int>(), how: how } }
}

impl Table {
    fn new() : Table { newTable(DEFINED) }

    fn len(view self) : int { self.d.keys.len }
    fn isEmpty(view self) : bool { self.d.keys.len == 0 }
    fn has(view self, view str key) : bool { self.d.index.has(key) }

    fn get(view self, view str key) : Value? {
        let i = self.d.index.get(key);
        if i == null { return null; }
        self.d.vals[i]
    }

    // at follows a dotted path of bare keys: doc.at("server.port").
    fn at(view self, view str path) : Value? {
        var t = self;
        var start = 0;
        loop {
            let dot = path.find(".", start);
            let key = path.sub(start, dot ?? path.len);
            let v = t.get(key);
            if dot == null || v == null { return v; }
            let next = v.asTable();
            if next == null { return null; }
            t = next;
            start = dot + 1;
        }
    }

    // set adds key, or replaces its value.
    fn set(ref self, str key, Value v) {
        let i = self.d.index.get(key);
        if i != null {
            ref self.d.vals.set(i, v);
            return;
        }
        ref self.d.index.set(key, self.d.keys.len);
        ref self.d.keys.push(key);
        ref self.d.vals.push(v);
    }

    // keys are the keys in order.
    fn keys(view self) : List<str> { self.d.keys }

    // iter gives (key, value) pairs in order: for k, v in table.
    fn iter(view self) : TableIter { TableIter { t: self, i: 0 } }

    fn getStr(view self, view str key) : str? { self.get(key)?.asStr() }
    fn getInt(view self, view str key) : int? { self.get(key)?.asInt() }
    fn getFloat(view self, view str key) : f64? { self.get(key)?.asFloat() }
    fn getBool(view self, view str key) : bool? { self.get(key)?.asBool() }
    fn getDateTime(view self, view str key) : DateTime? { self.get(key)?.asDateTime() }
    fn getArray(view self, view str key) : Array? { self.get(key)?.asArray() }
    fn getTable(view self, view str key) : Table? { self.get(key)?.asTable() }

    // equals compares keys and values, ignoring order.
    fn equals(view self, view Table o) : bool {
        if self.d.keys.len != o.d.keys.len { return false; }
        var i = 0;
        while i < self.d.keys.len {
            let v = o.get(self.d.keys[i]);
            if v == null || !self.d.vals[i].equals(v) { return false; }
            i += 1;
        }
        true
    }

    fn deepCopy(view self) : Table {
        var t = Table.new();
        var i = 0;
        while i < self.d.keys.len {
            ref t.set(self.d.keys[i], self.d.vals[i].deepCopy());
            i += 1;
        }
        t
    }

    fn format(view self, ref StrBuf b, str spec) { writeInlineTable(ref b, self); }
}

struct TableIter {
    priv Table t;
    priv int i;
}

impl TableIter {
    fn next(ref self) : (str, Value)? {
        if self.i >= self.t.d.keys.len { return null; }
        let i = self.i;
        self.i += 1;
        (self.t.d.keys[i], self.t.d.vals[i])
    }
}

struct ArrayData {
    List<Value> items;
    bool tables;    // made by [[header]]s: more of them may add to it
}

// Array is a list of values of any types.
struct Array {
    priv Shared<ArrayData> d;
}

impl Array {
    fn new() : Array { Array { d: new ArrayData { items: List<Value>(), tables: false } } }

    fn len(view self) : int { self.d.items.len }
    fn isEmpty(view self) : bool { self.d.items.len == 0 }
    fn slot(view self, int i) : *Value { self.d.items.slot(i) }
    fn get(view self, int i) : Value? { self.d.items.get(i) }
    fn push(ref self, Value v) { ref self.d.items.push(v); }

    fn equals(view self, view Array o) : bool {
        if self.d.items.len != o.d.items.len { return false; }
        var i = 0;
        while i < self.d.items.len {
            if !self.d.items[i].equals(o.d.items[i]) { return false; }
            i += 1;
        }
        true
    }

    fn deepCopy(view self) : Array {
        var a = Array.new();
        for v in self.d.items { ref a.push(v.deepCopy()); }
        a
    }

    fn format(view self, ref StrBuf b, str spec) { writeArray(ref b, self); }
}

// ---------------------------------------------------------------- parser

const TAB = 9;
const LF = 10;
const CR = 13;
const SPACE = 32;
const DQUOTE = 34;
const HASH = 35;
const SQUOTE = 39;
const PLUS = 43;
const COMMA = 44;
const MINUS = 45;
const DOT = 46;
const COLON = 58;
const EQUALS = 61;
const LBRACKET = 91;
const BACKSLASH = 92;
const RBRACKET = 93;
const UNDERSCORE = 95;
const LBRACE = 123;
const RBRACE = 125;

// parse reads a TOML document.
fn parse(str text) : Table ! TomlError unsafe {
    var ps = Parser { src: text, p: text.cstr(), n: text.len, pos: 0 };
    ref ps.document()
}

struct Parser {
    priv str src;
    priv *u8 p;
    priv int n;
    priv int pos;
}

fn isBare(u8 c) : bool {
    (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == UNDERSCORE || c == MINUS
}

fn isDigit(u8 c) : bool { c >= 48 && c <= 57 }

fn isHex(u8 c) : bool { isDigit(c) || (c >= 97 && c <= 102) || (c >= 65 && c <= 70) }

fn hexVal(u8 c) : int {
    if c <= 57 { return int(c - 48); }
    if c >= 97 { return int(c - 87); }
    int(c - 55)
}

impl Parser {
    fn at(view self, int i) : u8 unsafe { i < self.n ? self.p[i] : u8(0) }
    fn peek(view self) : u8 unsafe { self.pos < self.n ? self.p[self.pos] : u8(0) }

    // fail is a syntax error at byte offset at.
    fn fail(view self, int at, str why) : TomlError unsafe {
        var line = 1;
        var col = 1;
        var i = 0;
        let end = at < self.n ? at : self.n;
        while i < end {
            let c = self.p[i];
            if c == LF {
                line += 1;
                col = 1;
            } else if (c & 0xC0) != 0x80 {
                col += 1;
            }
            i += 1;
        }
        TomlError.Syntax(line, col, why)
    }

    fn document(ref self) : Table ! TomlError unsafe {
        ref self.checkUtf8()?;
        if self.n >= 3 && self.p[0] == 0xEF && self.p[1] == 0xBB && self.p[2] == 0xBF { self.pos = 3; }
        let root = Table.new();
        var cur = root;
        while true {
            ref self.skipWs();
            if self.pos >= self.n { break; }
            let c = self.p[self.pos];
            if c == LF || c == CR {
                ref self.newline()?;
                continue;
            }
            if c == HASH {
                ref self.comment()?;
                continue;
            }
            if c == LBRACKET {
                cur = ref self.header(root)?;
            } else {
                ref self.keyValue(cur)?;
            }
            ref self.lineEnd()?;
        }
        root
    }

    // checkUtf8 rejects input that is not UTF-8.
    fn checkUtf8(ref self) : bool ! TomlError unsafe {
        var i = 0;
        let n = self.n;
        let p = self.p;
        while i < n {
            let c = p[i];
            if c < 0x80 {
                i += 1;
                continue;
            }
            var need = 0;
            var cp = 0;
            var min = 0;
            if c >= 0xC2 && c <= 0xDF { need = 1; cp = int(c & 0x1F); min = 0x80; }
            else if c >= 0xE0 && c <= 0xEF { need = 2; cp = int(c & 0x0F); min = 0x800; }
            else if c >= 0xF0 && c <= 0xF4 { need = 3; cp = int(c & 0x07); min = 0x10000; }
            else { return self.fail(i, "invalid UTF-8"); }
            var k = 1;
            while k <= need {
                if i + k >= n || (p[i + k] & 0xC0) != 0x80 { return self.fail(i, "invalid UTF-8"); }
                cp = (cp << 6) | int(p[i + k] & 0x3F);
                k += 1;
            }
            if cp < min || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF) { return self.fail(i, "invalid UTF-8"); }
            i += need + 1;
        }
        true
    }

    fn skipWs(ref self) unsafe {
        while self.pos < self.n && (self.p[self.pos] == SPACE || self.p[self.pos] == TAB) { self.pos += 1; }
    }

    // newline takes LF or CRLF.
    fn newline(ref self) : bool ! TomlError unsafe {
        let c = self.peek();
        if c == LF {
            self.pos += 1;
            return true;
        }
        if c == CR && self.at(self.pos + 1) == LF {
            self.pos += 2;
            return true;
        }
        if c == CR { return self.fail(self.pos, "carriage return without a line feed"); }
        false
    }

    // comment skips a comment up to the end of its line.
    fn comment(ref self) : bool ! TomlError unsafe {
        self.pos += 1;
        while self.pos < self.n {
            let c = self.p[self.pos];
            if c == LF { break; }
            if c == CR {
                if self.at(self.pos + 1) == LF { break; }
                return self.fail(self.pos, "carriage return without a line feed");
            }
            if (c < 0x20 && c != TAB) || c == 0x7F { return self.fail(self.pos, "control character in a comment"); }
            self.pos += 1;
        }
        true
    }

    // lineEnd takes what may follow a key/value pair or header: spaces, a
    // comment, then a newline or the end.
    fn lineEnd(ref self) : bool ! TomlError unsafe {
        ref self.skipWs();
        if self.peek() == HASH { ref self.comment()?; }
        if self.pos >= self.n { return true; }
        let nl = ref self.newline()?;
        if !nl { return self.fail(self.pos, "expected the end of the line"); }
        true
    }

    // skipBlank skips spaces, newlines and comments (inside arrays).
    fn skipBlank(ref self) : bool ! TomlError unsafe {
        while self.pos < self.n {
            let c = self.p[self.pos];
            if c == SPACE || c == TAB {
                self.pos += 1;
            } else if c == LF || c == CR {
                ref self.newline()?;
            } else if c == HASH {
                ref self.comment()?;
            } else {
                break;
            }
        }
        true
    }

    // key reads a dotted key into its parts.
    fn key(ref self) : List<str> ! TomlError unsafe {
        var parts = List<str>();
        while true {
            ref self.skipWs();
            let c = self.peek();
            let start = self.pos;
            if c == DQUOTE {
                if self.at(self.pos + 1) == DQUOTE && self.at(self.pos + 2) == DQUOTE {
                    return self.fail(start, "a key cannot be a multi-line string");
                }
                ref parts.push(ref self.basicString()?);
            } else if c == SQUOTE {
                if self.at(self.pos + 1) == SQUOTE && self.at(self.pos + 2) == SQUOTE {
                    return self.fail(start, "a key cannot be a multi-line string");
                }
                ref parts.push(ref self.literalString()?);
            } else {
                while self.pos < self.n && isBare(self.p[self.pos]) { self.pos += 1; }
                if self.pos == start { return self.fail(start, "expected a key"); }
                ref parts.push(self.src.sub(start, self.pos));
            }
            ref self.skipWs();
            if self.peek() != DOT { break; }
            self.pos += 1;
        }
        parts
    }

    // keyValue reads key = value into t.
    fn keyValue(ref self, Table t) : bool ! TomlError unsafe {
        let kpos = self.pos;
        let parts = ref self.key()?;
        if self.peek() != EQUALS { return self.fail(self.pos, "expected = after a key"); }
        self.pos += 1;
        ref self.skipWs();
        let v = ref self.value()?;
        var tab = t;
        var i = 0;
        while i < parts.len - 1 {
            let k = parts[i];
            let ex = tab.get(k);
            if ex == null {
                let nt = newTable(DOTTED);
                ref tab.set(k, Value.Table(nt));
                tab = nt;
            } else {
                let sub = ex.asTable();
                if sub == null || sub.d.how != DOTTED {
                    return self.fail(kpos, "cannot add keys to {keyPath(parts, i + 1)}: it is defined elsewhere");
                }
                tab = sub;
            }
            i += 1;
        }
        let last = parts[parts.len - 1];
        if tab.has(last) { return self.fail(kpos, "duplicate key {keyPath(parts, parts.len)}"); }
        ref tab.set(last, v);
        true
    }

    // header reads a [table] or [[array of tables]] header and returns the
    // table that the lines after it fill.
    fn header(ref self, Table root) : Table ! TomlError unsafe {
        let hpos = self.pos;
        let many = self.at(self.pos + 1) == LBRACKET;
        self.pos += many ? 2 : 1;
        let parts = ref self.key()?;
        if self.peek() != RBRACKET { return self.fail(self.pos, "expected ] after a table name"); }
        self.pos += 1;
        if many {
            if self.peek() != RBRACKET { return self.fail(self.pos, "expected ]] after a table name"); }
            self.pos += 1;
        }
        var t = root;
        var i = 0;
        while i < parts.len - 1 {
            let k = parts[i];
            let ex = t.get(k);
            if ex == null {
                let nt = newTable(IMPLICIT);
                ref t.set(k, Value.Table(nt));
                t = nt;
            } else {
                match ex {
                    Table(sub) => {
                        if sub.d.how == INLINE {
                            return self.fail(hpos, "cannot add to the inline table {keyPath(parts, i + 1)}");
                        }
                        t = sub;
                    },
                    Array(a) => {
                        if !a.d.tables || a.isEmpty() {
                            return self.fail(hpos, "cannot add to the array {keyPath(parts, i + 1)}");
                        }
                        let lastT = a.d.items[a.len() - 1].asTable();
                        if lastT == null { return self.fail(hpos, "cannot add to the array {keyPath(parts, i + 1)}"); }
                        t = lastT;
                    },
                    _ => {
                        return self.fail(hpos, "{keyPath(parts, i + 1)} is already {kindOf(ex)}");
                    },
                }
            }
            i += 1;
        }
        let last = parts[parts.len - 1];
        let ex = t.get(last);
        let name = keyPath(parts, parts.len);
        if many {
            if ex == null {
                var a = Array.new();
                a.d.tables = true;
                let nt = newTable(DEFINED);
                ref a.push(Value.Table(nt));
                ref t.set(last, Value.Array(a));
                return nt;
            }
            let a = ex.asArray();
            if a == null || !a.d.tables { return self.fail(hpos, "{name} is already defined as {kindOf(ex)}"); }
            let nt = newTable(DEFINED);
            var arr = a;
            ref arr.push(Value.Table(nt));
            return nt;
        }
        if ex == null {
            let nt = newTable(DEFINED);
            ref t.set(last, Value.Table(nt));
            return nt;
        }
        var sub = ex.asTable();
        if sub == null { return self.fail(hpos, "{name} is already defined as {kindOf(ex)}"); }
        if sub.d.how != IMPLICIT { return self.fail(hpos, "table {name} is already defined"); }
        sub.d.how = DEFINED;
        sub
    }

    fn value(ref self) : Value ! TomlError unsafe {
        let c = self.peek();
        if c == DQUOTE {
            if self.at(self.pos + 1) == DQUOTE && self.at(self.pos + 2) == DQUOTE {
                return Value.String(ref self.multiString(DQUOTE)?);
            }
            return Value.String(ref self.basicString()?);
        }
        if c == SQUOTE {
            if self.at(self.pos + 1) == SQUOTE && self.at(self.pos + 2) == SQUOTE {
                return Value.String(ref self.multiString(SQUOTE)?);
            }
            return Value.String(ref self.literalString()?);
        }
        if c == LBRACKET { return ref self.array(); }
        if c == LBRACE { return ref self.inlineTable(); }
        if ref self.word("true") { return Value.Boolean(true); }
        if ref self.word("false") { return Value.Boolean(false); }
        // i and n start inf and nan
        if isDigit(c) || c == PLUS || c == MINUS || c == 105 || c == 110 { return ref self.numberOrDate(); }
        self.fail(self.pos, "expected a value")
    }

    // word takes w when it is the next thing and not the start of a longer word.
    fn word(ref self, view str w) : bool unsafe {
        let m = w.len;
        if self.pos + m > self.n || memcmp(mem.offset(self.p, self.pos), w.cstr(), m) != 0 { return false; }
        if self.pos + m < self.n && isBare(self.p[self.pos + m]) { return false; }
        self.pos += m;
        true
    }

    // escape reads the escape after a backslash at pos into b.
    fn escape(ref self, ref StrBuf b) : bool ! TomlError unsafe {
        let at = self.pos;
        let c = self.at(self.pos + 1);
        self.pos += 2;
        if c == 98 { ref b.writeByte(8); }
        else if c == 116 { ref b.writeByte(TAB); }
        else if c == 110 { ref b.writeByte(LF); }
        else if c == 102 { ref b.writeByte(12); }
        else if c == 114 { ref b.writeByte(CR); }
        else if c == DQUOTE { ref b.writeByte(DQUOTE); }
        else if c == BACKSLASH { ref b.writeByte(BACKSLASH); }
        else if c == 117 || c == 85 {
            let digits = c == 117 ? 4 : 8;
            var cp = 0;
            var k = 0;
            while k < digits {
                let h = self.at(self.pos + k);
                if !isHex(h) { return self.fail(at, "\\{c == 117 ? "u" : "U"} needs {digits} hex digits"); }
                cp = cp * 16 + hexVal(h);
                k += 1;
            }
            self.pos += digits;
            if cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF) { return self.fail(at, "not a Unicode scalar value"); }
            ref b.writeChar(char(u32(cp)));
        } else {
            return self.fail(at, "unknown escape");
        }
        true
    }

    // basicString reads "..." with escapes.
    fn basicString(ref self) : str ! TomlError unsafe {
        let start = self.pos;
        self.pos += 1;
        var b = StrBuf.new();
        var esc = false;
        var seg = self.pos;
        while true {
            if self.pos >= self.n { return self.fail(start, "string is not closed"); }
            let c = self.p[self.pos];
            if c == DQUOTE { break; }
            if c == BACKSLASH {
                ref b.writeBytes(mem.offset(self.p, seg), self.pos - seg);
                ref self.escape(ref b)?;
                esc = true;
                seg = self.pos;
                continue;
            }
            if c == LF || c == CR { return self.fail(self.pos, "newline in a single-line string"); }
            if (c < 0x20 && c != TAB) || c == 0x7F { return self.fail(self.pos, "control character in a string"); }
            self.pos += 1;
        }
        let close = self.pos;
        self.pos += 1;
        // without escapes the text is the input as it is
        if !esc { return self.src.sub(start + 1, close); }
        ref b.writeBytes(mem.offset(self.p, seg), close - seg);
        ref b.take()
    }

    // literalString reads '...', taken as it is.
    fn literalString(ref self) : str ! TomlError unsafe {
        let start = self.pos;
        self.pos += 1;
        while true {
            if self.pos >= self.n { return self.fail(start, "string is not closed"); }
            let c = self.p[self.pos];
            if c == SQUOTE { break; }
            if c == LF || c == CR { return self.fail(self.pos, "newline in a single-line string"); }
            if (c < 0x20 && c != TAB) || c == 0x7F { return self.fail(self.pos, "control character in a string"); }
            self.pos += 1;
        }
        let s = self.src.sub(start + 1, self.pos);
        self.pos += 1;
        s
    }

    // multiString reads """...""" (q is ") or '''...''' (q is '). A newline
    // right after the opening quotes is dropped and CRLF becomes LF.
    fn multiString(ref self, u8 q) : str ! TomlError unsafe {
        let start = self.pos;
        self.pos += 3;
        if self.peek() == LF {
            self.pos += 1;
        } else if self.peek() == CR && self.at(self.pos + 1) == LF {
            self.pos += 2;
        }
        var b = StrBuf.new();
        while true {
            if self.pos >= self.n { return self.fail(start, "string is not closed"); }
            let c = self.p[self.pos];
            if c == q {
                var run = 1;
                while self.at(self.pos + run) == q { run += 1; }
                if run >= 3 {
                    if run > 5 { return self.fail(self.pos, "too many quotes at the end of a string"); }
                    ref b.writeRepeat(q, run - 3);
                    self.pos += run;
                    break;
                }
                ref b.writeRepeat(q, run);
                self.pos += run;
                continue;
            }
            if c == BACKSLASH && q == DQUOTE {
                // a backslash ending a line trims the whitespace after it
                var k = self.pos + 1;
                while self.at(k) == SPACE || self.at(k) == TAB { k += 1; }
                if self.at(k) == LF || (self.at(k) == CR && self.at(k + 1) == LF) {
                    self.pos = k;
                    while self.pos < self.n {
                        let w = self.p[self.pos];
                        if w == SPACE || w == TAB || w == LF {
                            self.pos += 1;
                        } else if w == CR && self.at(self.pos + 1) == LF {
                            self.pos += 2;
                        } else {
                            break;
                        }
                    }
                    continue;
                }
                ref self.escape(ref b)?;
                continue;
            }
            if c == CR {
                if self.at(self.pos + 1) != LF { return self.fail(self.pos, "carriage return without a line feed"); }
                ref b.writeByte(LF);
                self.pos += 2;
                continue;
            }
            if (c < 0x20 && c != TAB && c != LF) || c == 0x7F { return self.fail(self.pos, "control character in a string"); }
            ref b.writeByte(c);
            self.pos += 1;
        }
        ref b.take()
    }

    fn array(ref self) : Value ! TomlError unsafe {
        self.pos += 1;
        var a = Array.new();
        while true {
            ref self.skipBlank()?;
            if self.peek() == RBRACKET {
                self.pos += 1;
                break;
            }
            if self.pos >= self.n { return self.fail(self.pos, "array is not closed"); }
            ref a.push(ref self.value()?);
            ref self.skipBlank()?;
            let c = self.peek();
            if c == COMMA {
                self.pos += 1;
                continue;
            }
            if c == RBRACKET {
                self.pos += 1;
                break;
            }
            return self.fail(self.pos, "expected , or ] in an array");
        }
        Value.Array(a)
    }

    fn inlineTable(ref self) : Value ! TomlError unsafe {
        self.pos += 1;
        var t = newTable(DOTTED);
        ref self.skipWs();
        if self.peek() == RBRACE {
            self.pos += 1;
            t.d.how = INLINE;
            return Value.Table(t);
        }
        while true {
            ref self.skipWs();
            ref self.keyValue(t)?;
            ref self.skipWs();
            let c = self.peek();
            if c == COMMA {
                self.pos += 1;
                ref self.skipWs();
                if self.peek() == RBRACE { return self.fail(self.pos, "trailing comma in an inline table"); }
                continue;
            }
            if c == RBRACE {
                self.pos += 1;
                break;
            }
            return self.fail(self.pos, "expected , or } in an inline table");
        }
        t.d.how = INLINE;
        Value.Table(t)
    }

    // digits reports whether bytes [a, a + k) are all digits.
    fn digits(view self, int a, int k) : bool unsafe {
        if a + k > self.n { return false; }
        var i = 0;
        while i < k {
            if !isDigit(self.p[a + i]) { return false; }
            i += 1;
        }
        true
    }

    fn num(view self, int a, int k) : int unsafe {
        var v = 0;
        var i = 0;
        while i < k {
            v = v * 10 + int(self.p[a + i] - 48);
            i += 1;
        }
        v
    }

    fn numberOrDate(ref self) : Value ! TomlError unsafe {
        let start = self.pos;
        if self.digits(start, 4) && self.at(start + 4) == MINUS { return ref self.dateTime(); }
        if self.digits(start, 2) && self.at(start + 2) == COLON {
            var d = DateTime { kind: .LocalTime };
            ref self.time(ref d)?;
            return Value.DateTime(d);
        }
        var end = start;
        while end < self.n && (isBare(self.p[end]) || self.p[end] == PLUS || self.p[end] == DOT) { end += 1; }
        self.pos = end;
        var s = start;
        let sign = self.p[s];
        if sign == PLUS || sign == MINUS { s += 1; }
        let neg = sign == MINUS;
        let m = end - s;
        if m == 3 && memcmp(mem.offset(self.p, s), "inf".cstr(), 3) == 0 {
            return Value.Float(neg ? -1.0 / 0.0 : 1.0 / 0.0);
        }
        if m == 3 && memcmp(mem.offset(self.p, s), "nan".cstr(), 3) == 0 {
            let f64 nan = 0.0 / 0.0;
            return Value.Float(nan);
        }
        if m == 0 { return self.fail(start, "expected a value"); }
        if self.p[s] == 48 && s + 1 < end {
            let base = self.p[s + 1];
            var radix = 0;
            if base == 120 { radix = 16; } else if base == 111 { radix = 8; } else if base == 98 { radix = 2; }
            if radix != 0 {
                if s != start { return self.fail(start, "a hexadecimal, octal or binary integer has no sign"); }
                return Value.Integer(self.radixInt(s + 2, end, radix)?);
            }
        }
        var isFloat = false;
        var i = s;
        while i < end {
            let c = self.p[i];
            if c == DOT || c == 101 || c == 69 { isFloat = true; }
            i += 1;
        }
        if isFloat { return Value.Float(self.float(start, s, end)?); }
        Value.Integer(self.decimalInt(start, s, end, neg)?)
    }

    // underscores checks that [a, b) is digits with single underscores
    // between them, where ok says what a digit is.
    fn underscores(view self, int a, int b, int radix) : bool unsafe {
        if a >= b { return false; }
        var i = a;
        var prevDigit = false;
        while i < b {
            let c = self.p[i];
            if c == UNDERSCORE {
                if !prevDigit { return false; }
                prevDigit = false;
            } else {
                let ok = radix == 16 ? isHex(c) : (c >= 48 && int(c - 48) < radix);
                if !ok { return false; }
                prevDigit = true;
            }
            i += 1;
        }
        prevDigit
    }

    fn decimalInt(view self, int start, int s, int end, bool neg) : int ! TomlError unsafe {
        if !self.underscores(s, end, 10) { return self.fail(start, "invalid number"); }
        if self.p[s] == 48 && end - s > 1 { return self.fail(start, "leading zeros are not allowed"); }
        // accumulate negatively so the minimum fits
        var v = 0;
        var i = s;
        while i < end {
            let c = self.p[i];
            if c != UNDERSCORE {
                let d = int(c - 48);
                if v < (-9223372036854775807 - 1 + d) / 10 { return self.fail(start, "integer out of range"); }
                v = v * 10 - d;
            }
            i += 1;
        }
        if neg { return v; }
        if v == -9223372036854775807 - 1 { return self.fail(start, "integer out of range"); }
        -v
    }

    fn radixInt(view self, int a, int end, int radix) : int ! TomlError unsafe {
        if !self.underscores(a, end, radix) { return self.fail(a - 2, "invalid number"); }
        var u64 v = 0;
        var i = a;
        let shift = radix == 16 ? 4 : (radix == 8 ? 3 : 1);
        while i < end {
            let c = self.p[i];
            if c != UNDERSCORE {
                if (v >> u64(63 - shift)) != 0 { return self.fail(a - 2, "integer out of range"); }
                v = (v << u64(shift)) | u64(hexVal(c));
            }
            i += 1;
        }
        if v > 9223372036854775807 { return self.fail(a - 2, "integer out of range"); }
        int(v)
    }

    // float checks TOML's float syntax over [s, end) and converts it.
    fn float(view self, int start, int s, int end) : f64 ! TomlError unsafe {
        var i = s;
        while i < end && self.p[i] != DOT && self.p[i] != 101 && self.p[i] != 69 { i += 1; }
        if !self.underscores(s, i, 10) { return self.fail(start, "invalid float"); }
        if self.p[s] == 48 && i - s > 1 { return self.fail(start, "leading zeros are not allowed"); }
        if i < end && self.p[i] == DOT {
            let f = i + 1;
            i = f;
            while i < end && self.p[i] != 101 && self.p[i] != 69 { i += 1; }
            if !self.underscores(f, i, 10) { return self.fail(start, "invalid float"); }
        }
        if i < end {
            var e = i + 1;
            if e < end && (self.p[e] == PLUS || self.p[e] == MINUS) { e += 1; }
            if !self.underscores(e, end, 10) { return self.fail(start, "invalid float"); }
        }
        // strtod wants the digits without underscores and NUL-terminated
        var b = StrBuf.withCapacity(end - start);
        var k = start;
        while k < end {
            if self.p[k] != UNDERSCORE { ref b.writeByte(self.p[k]); }
            k += 1;
        }
        let text = ref b.take();
        var f64 fast = 0.0;
        if parseF64(core.strData(text), core.strLen(text), ref fast) { return fast; }
        strtod(text.cstr(), mem.null<u8>())
    }

    fn dateTime(ref self) : Value ! TomlError unsafe {
        let start = self.pos;
        if !(self.digits(start, 4) && self.at(start + 4) == MINUS && self.digits(start + 5, 2) && self.at(start + 7) == MINUS && self.digits(start + 8, 2)) {
            return self.fail(start, "invalid date");
        }
        var d = DateTime { kind: .LocalDate, date: time.Date { year: self.num(start, 4), month: self.num(start + 5, 2), day: self.num(start + 8, 2) } };
        let dd = d.date;
        if dd.month < 1 || dd.month > 12 || dd.day < 1 || dd.day > time.daysInMonth(dd.year, dd.month) { return self.fail(start, "invalid date"); }
        self.pos = start + 10;
        let sep = self.peek();
        let timeNext = sep == 84 || sep == 116 || (sep == SPACE && self.digits(self.pos + 1, 2) && self.at(self.pos + 3) == COLON);
        if !timeNext {
            if isBare(sep) || sep == COLON || sep == DOT { return self.fail(start, "invalid date"); }
            return Value.DateTime(d);
        }
        self.pos += 1;
        d.kind = .LocalDateTime;
        ref self.time(ref d)?;
        let z = self.peek();
        if z == 90 || z == 122 {
            self.pos += 1;
            d.kind = .OffsetDateTime;
        } else if z == PLUS || z == MINUS {
            let o = self.pos + 1;
            if !(self.digits(o, 2) && self.at(o + 2) == COLON && self.digits(o + 3, 2)) { return self.fail(self.pos, "invalid offset"); }
            let h = self.num(o, 2);
            let m = self.num(o + 3, 2);
            if h > 23 || m > 59 { return self.fail(self.pos, "invalid offset"); }
            d.offset = (z == MINUS ? -1 : 1) * (h * 3600 + m * 60);
            d.kind = .OffsetDateTime;
            self.pos = o + 5;
        }
        if isBare(self.peek()) || self.peek() == COLON || self.peek() == DOT { return self.fail(start, "invalid date-time"); }
        Value.DateTime(d)
    }

    // time reads HH:MM:SS with an optional fraction into d.
    fn time(ref self, ref DateTime d) : bool ! TomlError unsafe {
        let t = self.pos;
        if !(self.digits(t, 2) && self.at(t + 2) == COLON && self.digits(t + 3, 2) && self.at(t + 5) == COLON && self.digits(t + 6, 2)) {
            return self.fail(t, "invalid time");
        }
        let hour = self.num(t, 2);
        let minute = self.num(t + 3, 2);
        let second = self.num(t + 6, 2);
        if hour > 23 || minute > 59 || second > 60 { return self.fail(t, "invalid time"); }
        self.pos = t + 8;
        var nano = 0;
        if self.peek() == DOT {
            self.pos += 1;
            var k = 0;
            var ns = 0;
            while self.pos < self.n && isDigit(self.p[self.pos]) {
                // digits past nanoseconds are dropped
                if k < 9 { ns = ns * 10 + int(self.p[self.pos] - 48); }
                k += 1;
                self.pos += 1;
            }
            if k == 0 { return self.fail(t, "invalid time"); }
            while k < 9 {
                ns *= 10;
                k += 1;
            }
            nano = ns;
        }
        d.time = time.Time { hour: hour, minute: minute, second: second, nano: nano };
        if d.kind == DateKind.LocalTime && (isBare(self.peek()) || self.peek() == COLON || self.peek() == DOT || self.peek() == PLUS) {
            return self.fail(t, "invalid time");
        }
        true
    }
}

// kindOf names a value's type with its article: "an integer".
fn kindOf(view Value v) : str {
    let t = v.typeName();
    let c = t.byteAt(0);
    c == 97 || c == 105 ? "an {t}" : "a {t}"
}

fn keyPath(view List<str> parts, int n) : str {
    var b = StrBuf.new();
    var i = 0;
    while i < n {
        if i > 0 { ref b.writeByte(DOT); }
        writeKey(ref b, parts[i]);
        i += 1;
    }
    ref b.take()
}

// ---------------------------------------------------------------- writer

// encode writes t as a TOML document: its plain values, then a [header]
// for each table and a [[header]] for each array of tables inside it.
fn encode(view Table t) : str {
    var b = StrBuf.new();
    var path = List<str>();
    writeBody(ref b, t, ref path);
    ref b.take()
}

fn isTableArray(view Value v) : bool {
    let a = v.asArray();
    if a == null || a.isEmpty() { return false; }
    for x in a.d.items {
        if x.asTable() == null { return false; }
    }
    true
}

fn isSection(view Value v) : bool { v.asTable() != null || isTableArray(v) }

fn writeBody(ref StrBuf b, view Table t, ref List<str> path) {
    var i = 0;
    let n = t.d.keys.len;
    while i < n {
        let v = t.d.vals[i];
        if !isSection(v) {
            writeKey(ref b, t.d.keys[i]);
            ref b.write(" = ");
            writeValue(ref b, v);
            ref b.writeByte(LF);
        }
        i += 1;
    }
    i = 0;
    while i < n {
        let v = t.d.vals[i];
        ref path.push(t.d.keys[i]);
        let sub = v.asTable();
        if sub != null {
            // a table holding only tables needs no header of its own
            var plain = sub.isEmpty();
            for x in sub.d.vals {
                if !isSection(x) { plain = true; }
            }
            if plain {
                if b.len() > 0 { ref b.writeByte(LF); }
                ref b.writeByte(LBRACKET);
                writePath(ref b, path);
                ref b.write("]\n");
            }
            writeBody(ref b, sub, ref path);
        } else if isTableArray(v) {
            let a = v.asArray() ?? Array.new();
            for x in a.d.items {
                if b.len() > 0 { ref b.writeByte(LF); }
                ref b.write("[[");
                writePath(ref b, path);
                ref b.write("]]\n");
                writeBody(ref b, x.asTable() ?? Table.new(), ref path);
            }
        }
        ref path.pop();
        i += 1;
    }
}

fn writePath(ref StrBuf b, view List<str> path) {
    var i = 0;
    while i < path.len {
        if i > 0 { ref b.writeByte(DOT); }
        writeKey(ref b, path[i]);
        i += 1;
    }
}

fn writeKey(ref StrBuf b, view str k) {
    var bare = k.len > 0;
    var i = 0;
    while bare && i < k.len {
        if !isBare(k.byteAt(i)) { bare = false; }
        i += 1;
    }
    if bare {
        ref b.write(k);
    } else {
        writeString(ref b, k);
    }
}

fn writeString(ref StrBuf b, view str s) unsafe {
    ref b.writeByte(DQUOTE);
    let p = s.cstr();
    let n = s.len;
    var seg = 0;
    var i = 0;
    while i < n {
        let c = p[i];
        if c == DQUOTE || c == BACKSLASH || c < 0x20 || c == 0x7F {
            ref b.writeBytes(mem.offset(p, seg), i - seg);
            if c == DQUOTE { ref b.write("\\\""); }
            else if c == BACKSLASH { ref b.write("\\\\"); }
            else if c == LF { ref b.write("\\n"); }
            else if c == TAB { ref b.write("\\t"); }
            else if c == CR { ref b.write("\\r"); }
            else if c == 8 { ref b.write("\\b"); }
            else if c == 12 { ref b.write("\\f"); }
            else { ref b.write("\\u{int(c):04X}"); }
            seg = i + 1;
        }
        i += 1;
    }
    ref b.writeBytes(mem.offset(p, seg), n - seg);
    ref b.writeByte(DQUOTE);
}

fn writeValue(ref StrBuf b, view Value v) {
    match v {
        String(s) => writeString(ref b, s),
        Integer(i) => ref b.write("{i}"),
        Float(f) => ref b.write("{f}"),
        Boolean(x) => ref b.write(x ? "true" : "false"),
        DateTime(d) => ref b.write("{d}"),
        Array(a) => writeArray(ref b, a),
        Table(t) => writeInlineTable(ref b, t),
    }
}

fn writeArray(ref StrBuf b, view Array a) {
    ref b.writeByte(LBRACKET);
    var i = 0;
    while i < a.d.items.len {
        if i > 0 { ref b.write(", "); }
        writeValue(ref b, a.d.items[i]);
        i += 1;
    }
    ref b.writeByte(RBRACKET);
}

fn writeInlineTable(ref StrBuf b, view Table t) {
    if t.isEmpty() {
        ref b.write("{{}}");
        return;
    }
    ref b.write("{{ ");
    var i = 0;
    while i < t.d.keys.len {
        if i > 0 { ref b.write(", "); }
        writeKey(ref b, t.d.keys[i]);
        ref b.write(" = ");
        writeValue(ref b, t.d.vals[i]);
        i += 1;
    }
    ref b.write(" }}");
}
