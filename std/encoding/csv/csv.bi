// csv: comma-separated values (RFC 4180), a streaming reader and a writer.
//
//   for row in csv.parse(text, { header: true }) {
//       print("{row.field("name") ?? ""}: {row[1]}");
//   }
//
// Rows and their fields are views into the reader's buffer: reading them
// allocates nothing per field. A field holding doubled quotes is unescaped
// into a scratch buffer the reader reuses. A Row stays valid until the
// next read; copy what you keep with str() or toList().

import std.io.fs;

enum Mode { strict, lenient }

struct Options {
    char delimiter = ',';
    char quote = '"';
    bool header = false;    // the first record names the columns
    // strict: RFC 4180, every row as long as the first; lenient: stray
    // quotes are text, an unclosed quote runs to the end, rows may differ
    Mode mode = .strict;
    bool crlf = false;      // the writer ends rows with \r\n instead of \n
}

enum CsvError {
    from fs.IoError,
    Syntax(int line, int col, str why),
}

impl CsvError {
    // message is "line:col: why", or the I/O error.
    fn message(view self) : str {
        match self {
            IoError(e) => "{e}",
            Syntax(l, c, w) => "{l}:{c}: {w}",
        }
    }
}

const LF = 10;
const CR = 13;
const CHUNK = 65536;

// Field is one field of a row: a view of its bytes, unescaped.
struct Field {
    priv *u8 p;
    priv int n;
}

impl Field {
    fn len(view self) : int { self.n }
    fn isEmpty(view self) : bool { self.n == 0 }
    fn byteAt(view self, int i) : u8 unsafe { self.p[core.checkIndex(i, self.n)] }

    // str copies the field into a str.
    fn str(view self) : str unsafe { core.strFromBytes(self.p, self.n) }

    // eq compares the field with s without copying it.
    fn eq(view self, view str s) : bool unsafe {
        self.n == s.len && (self.n == 0 || memcmp(self.p, s.cstr(), self.n) == 0)
    }

    // parseInt reads a decimal integer, allowing spaces around it.
    fn parseInt(view self) : int ! ParseError unsafe {
        var a = 0;
        var b = self.n;
        while a < b && isSpaceByte(self.p[a]) { a += 1; }
        while b > a && isSpaceByte(self.p[b - 1]) { b -= 1; }
        if a == b { return ParseError.Empty; }
        var neg = false;
        if self.p[a] == 45 || self.p[a] == 43 {
            neg = self.p[a] == 45;
            a += 1;
        }
        if a == b { return ParseError.Invalid(self.str()); }
        // accumulate negatively so i64's minimum fits
        var v = 0;
        while a < b {
            let c = self.p[a];
            if c < 48 || c > 57 { return ParseError.Invalid(self.str()); }
            let d = int(c - 48);
            if v < (-9223372036854775807 - 1 + d) / 10 { return ParseError.Invalid(self.str()); }
            v = v * 10 - d;
            a += 1;
        }
        if !neg {
            if v == -9223372036854775807 - 1 { return ParseError.Invalid(self.str()); }
            return -v;
        }
        v
    }

    // parseFloat reads a float as str.parseFloat does.
    fn parseFloat(view self) : f64 ! ParseError unsafe {
        if self.n >= 64 { return self.str().parseFloat(); }
        var [64]u8 tmp;
        let t = mem.cast<u8>(mem.addr(tmp));
        memcpy(t, self.p, self.n);
        t[self.n] = 0;
        var a = 0;
        var b = self.n;
        while a < b && isSpaceByte(t[a]) { a += 1; }
        while b > a && isSpaceByte(t[b - 1]) { b -= 1; }
        if a == b { return ParseError.Empty; }
        t[b] = 0;
        var f64 fast = 0.0;
        if parseF64(mem.offset(t, a), b - a, ref fast) { return fast; }
        var end = mem.null<u8>();
        let v = strtod(mem.offset(t, a), mem.cast<u8>(mem.addr(end)));
        if core.bitcast<int>(end) != core.bitcast<int>(t) + b { return ParseError.Invalid(self.str()); }
        v
    }

    fn format(view self, ref StrBuf b, str spec) unsafe { ref b.writeBytes(self.p, self.n); }
}

// Row is one record. row[i] is its i-th Field; with a header,
// row.field("name") finds one by column name.
struct Row {
    priv Slice<Field> fields;
    priv Slice<str> names;
    priv int line;
}

impl Row {
    fn len(view self) : int { self.fields.len }
    fn slot(view self, int i) : *Field { self.fields.slot(i) }

    // get is field i, or null past the end of the row.
    fn get(view self, int i) : Field? {
        if i < 0 || i >= self.fields.len { return null; }
        self.fields[i]
    }

    // field is the field in the column the header names name.
    fn field(view self, view str name) : Field? {
        var i = 0;
        while i < self.names.len {
            if self.names[i] == name { return self.get(i); }
            i += 1;
        }
        null
    }

    // line is the line the record starts on, from 1.
    fn line(view self) : int { self.line }

    fn toList(view self) : List<str> {
        var out = List<str>.withCapacity(self.fields.len);
        for f in self.fields { ref out.push(f.str()); }
        out
    }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.writeByte(91);
        var i = 0;
        while i < self.fields.len {
            if i > 0 { ref b.write(", "); }
            core.fmtQuoted(ref b, self.fields[i].str(), "");
            i += 1;
        }
        ref b.writeByte(93);
    }
}

// Span is a field while its record is read: an offset into the input, or
// into the scratch buffer when it was unescaped.
struct Span {
    int start;
    int n;
    bool scratch;
}

// Reader reads records one at a time from a str or an fs.File. It is a
// handle: copies (a for loop takes one) share the position and the error.
struct Reader {
    priv Shared<ReaderState> s;
}

// ReaderState is a Reader's buffers and position.
struct ReaderState {
    priv u8 delim;
    priv u8 quote;
    priv bool header;
    priv bool strict;
    priv str text;          // the input, when reading a str
    priv List<u8> buf;      // the unread part of a file
    priv fs.File? file;
    priv *u8 data;          // the bytes being read: text's or buf's
    priv int end;
    priv bool eof;          // nothing follows data[end - 1]
    priv int pos;
    priv int line;
    priv int lineStart;     // offset of the current line in data
    priv int recLine;       // the line the last record started on
    priv bool started;      // past the BOM and the header
    priv int want;          // fields per record in strict mode, or -1
    priv List<Span> spans;
    priv List<Field> fields;
    priv StrBuf scratch;
    priv List<str> names;
    priv CsvError? failed;
}

fn checkByte(char c) : u8 {
    if u32(c) > 127 { panic("csv: delimiter and quote must be ASCII"); }
    u8.wrap(u32(c))
}

fn newReader(view Options opts) : ReaderState {
    let d = checkByte(opts.delimiter);
    let q = checkByte(opts.quote);
    if d == q || d == LF || d == CR || q == LF || q == CR { panic("csv: bad delimiter or quote"); }
    ReaderState {
        delim: d, quote: q, header: opts.header, strict: opts.mode == .strict,
        text: "", buf: List<u8>(), file: null, data: mem.null<u8>(), end: 0, eof: true,
        pos: 0, line: 1, lineStart: 0, recLine: 0, started: false, want: -1,
        spans: List<Span>(), fields: List<Field>(), scratch: StrBuf.new(), names: List<str>(), failed: null,
    }
}

// parse reads records from text. Iterate it with for (then check err()),
// or call read().
fn parse(str text, Options opts = {}) : Reader {
    var r = newReader(opts);
    r.text = text;
    r.data = text.cstr();
    r.end = text.len;
    Reader { s: Shared<ReaderState>.new(r) }
}

// fromFile reads records from an open file, CHUNK bytes at a time. The
// file stays open; close it when done.
fn fromFile(fs.File f, Options opts = {}) : Reader {
    var r = newReader(opts);
    r.file = f;
    r.eof = false;
    Reader { s: Shared<ReaderState>.new(r) }
}

// readAll reads every record of text into lists of strings, the header
// included.
fn readAll(str text, Options opts = {}) : List<List<str>> ! CsvError {
    var o = opts;
    o.header = false;
    var r = parse(text, o);
    var out = List<List<str>>();
    loop {
        let row = ref r.read()?;
        if row == null { break; }
        ref out.push(row.toList());
    }
    out
}

const NEED = 1;   // the record runs past the buffered input
const DONE = 2;   // no more records

impl Reader {
    // read returns the next record, or null at the end of the input.
    fn read(ref self) : Row? ! CsvError { ref self.s.read() }

    // next is read for for loops: an error ends the loop and is kept in err().
    fn next(ref self) : Row? {
        if self.s.failed != null { return null; }
        match ref self.s.read() {
            Ok(r) => r,
            Err(e) => {
                self.s.failed = e;
                null
            },
        }
    }

    // err is the error that ended a for loop, if one did.
    fn err(view self) : CsvError? { self.s.failed }

    // header returns the column names, reading the header record first if
    // it was not read yet. It is empty without Options.header.
    fn header(ref self) : Slice<str> ! CsvError {
        if !self.s.started {
            ref self.s.start()?;
        }
        self.s.names.asSlice()
    }

    // column is the index of the column named name.
    fn column(view self, view str name) : int? { self.s.names.asSlice().indexOf(name) }

    // line is the line the reader has reached, from 1.
    fn line(view self) : int { self.s.line }
}

impl ReaderState {
    fn read(ref self) : Row? ! CsvError {
        if !self.started {
            ref self.start()?;
        }
        let got = ref self.record()?;
        if !got { return null; }
        Row { fields: self.fields.asSlice(), names: self.names.asSlice(), line: self.recLine }
    }

    // start skips a UTF-8 byte order mark and reads the header.
    fn start(ref self) : void ! CsvError unsafe {
        self.started = true;
        while !self.eof && self.end - self.pos < 3 { ref self.fill()?; }
        let d = self.data;
        let p = self.pos;
        if self.end - p >= 3 && d[p] == 0xEF && d[p + 1] == 0xBB && d[p + 2] == 0xBF {
            self.pos = p + 3;
            self.lineStart = p + 3;
        }
        if !self.header { return; }
        let got = ref self.record()?;
        if got {
            for f in self.fields { ref self.names.push(f.str()); }
        }
    }

    // fill moves the unread input to the front of the buffer and reads
    // more from the file after it.
    priv fn fill(ref self) : void ! CsvError unsafe {
        let p = self.pos;
        if p > 0 {
            let keep = self.end - p;
            let base = self.buf.asSlice().data();
            memmove(base, mem.offset(base, p), keep);
            ref self.buf.truncate(keep);
            self.lineStart -= p;
            self.pos = 0;
        }
        var f = self.file;
        var n = 0;
        if f != null {
            n = ref f.read(ref self.buf, CHUNK)?;
        }
        if n == 0 { self.eof = true; }
        self.data = self.buf.asSlice().data();
        self.end = self.buf.len;
    }

    // record reads the next record into fields: false at the end of the
    // input. A record cut off by the end of the buffer is read again from
    // its start once more input is in.
    priv fn record(ref self) : bool ! CsvError {
        loop {
            let pos0 = self.pos;
            let line0 = self.line;
            let ls0 = self.lineStart;
            let st = ref self.scan()?;
            if st == 0 { return true; }
            if st == DONE { return false; }
            self.pos = pos0;
            self.line = line0;
            self.lineStart = ls0;
            ref self.fill()?;
        }
    }

    priv fn fail(view self, int line, int ls, int at, str why) : CsvError unsafe {
        // the column counts characters, not bytes
        var col = 1;
        var i = ls < 0 ? 0 : ls;
        while i < at {
            if (self.data[i] & 0xC0) != 0x80 { col += 1; }
            i += 1;
        }
        CsvError.Syntax(line, col, why)
    }

    // scan reads one record from the buffered input: 0 when it got one,
    // NEED when the input ends inside it before the end of the file, DONE
    // at the end. Only a complete record updates pos.
    priv fn scan(ref self) : int ! CsvError unsafe {
        let d = self.data;
        let end = self.end;
        let eof = self.eof;
        let delim = self.delim;
        let quote = self.quote;
        let strict = self.strict;
        var pos = self.pos;
        var line = self.line;
        var ls = self.lineStart;
        // blank lines hold no record
        loop {
            if pos >= end {
                if !eof { return NEED; }
                self.pos = pos;
                self.line = line;
                self.lineStart = ls;
                return DONE;
            }
            let c = d[pos];
            if c == LF {
                pos += 1;
            } else if c == CR {
                if pos + 1 >= end {
                    if !eof { return NEED; }
                    pos += 1;
                } else if d[pos + 1] == LF {
                    pos += 2;
                } else {
                    break;
                }
            } else {
                break;
            }
            line += 1;
            ls = pos;
        }
        self.recLine = line;
        ref self.spans.clear();
        ref self.scratch.clear();
        loop {
            if pos < end && d[pos] == quote {
                let qpos = pos;
                let qline = line;
                let qls = ls;
                pos += 1;
                let start = pos;
                var seg = pos;          // start of the part not yet in scratch
                var esc = false;        // the field is in scratch
                let s0 = self.scratch.len();
                var stop = end;         // where the field's text ends
                loop {
                    while pos < end && d[pos] != quote {
                        if d[pos] == LF {
                            line += 1;
                            ls = pos + 1;
                        }
                        pos += 1;
                    }
                    if pos >= end {
                        if !eof { return NEED; }
                        if strict { return self.fail(qline, qls, qpos, "quoted field is not closed"); }
                        break;
                    }
                    if pos + 1 >= end && !eof { return NEED; }
                    let after = pos + 1;
                    if after < end && d[after] == quote {
                        // a doubled quote is one quote
                        ref self.scratch.writeBytes(mem.offset(d, seg), after - seg);
                        esc = true;
                        pos = after + 1;
                        seg = pos;
                        continue;
                    }
                    var closes = after >= end || d[after] == delim || d[after] == LF;
                    if !closes && d[after] == CR {
                        if after + 1 >= end {
                            if !eof { return NEED; }
                            closes = true;
                        } else {
                            closes = d[after + 1] == LF;
                        }
                    }
                    if closes {
                        stop = pos;
                        pos = after;
                        break;
                    }
                    if strict { return self.fail(line, ls, after, "text after a closing quote"); }
                    // lenient: the quote is text
                    pos = after;
                }
                if esc {
                    ref self.scratch.writeBytes(mem.offset(d, seg), stop - seg);
                    ref self.spans.push(Span { start: s0, n: self.scratch.len() - s0, scratch: true });
                } else {
                    ref self.spans.push(Span { start: start, n: stop - start, scratch: false });
                }
            } else {
                let start = pos;
                while pos < end {
                    let c = d[pos];
                    if c == delim || c == LF { break; }
                    if c == CR {
                        if pos + 1 >= end {
                            if !eof { return NEED; }
                            break;
                        }
                        if d[pos + 1] == LF { break; }
                    } else if c == quote && strict {
                        return self.fail(line, ls, pos, "quote in an unquoted field");
                    }
                    pos += 1;
                }
                if pos >= end && !eof { return NEED; }
                ref self.spans.push(Span { start: start, n: pos - start, scratch: false });
            }
            if pos >= end { break; }
            let c = d[pos];
            if c == delim {
                pos += 1;
                continue;
            }
            if c == CR { pos += 1; }
            if pos < end && d[pos] == LF { pos += 1; }
            line += 1;
            ls = pos;
            break;
        }
        let n = self.spans.len;
        if strict {
            if self.want < 0 {
                self.want = n;
            } else if n != self.want {
                return CsvError.Syntax(self.recLine, 1, "record has {n} fields, the first had {self.want}");
            }
        }
        self.pos = pos;
        self.line = line;
        self.lineStart = ls;
        ref self.fields.clear();
        let sd = self.scratch.rawData();
        for sp in self.spans {
            ref self.fields.push(Field { p: mem.offset(sp.scratch ? sd : d, sp.start), n: sp.n });
        }
        0
    }
}

// Writer builds CSV text in memory; take() or flush() hands it over.
//
//   var w = csv.writer();
//   ref w.writeRow(["name", "note"]);
//   ref w.field("ryan");
//   ref w.field("says \"hi\", twice");
//   ref w.endRow();
struct Writer {
    priv StrBuf out;
    priv StrBuf tmp;
    priv u8 delim;
    priv u8 quote;
    priv bool crlf;
    priv int n;             // fields in the current row
    priv bool firstEmpty;   // its first field is empty
}

fn writer(Options opts = {}) : Writer {
    let d = checkByte(opts.delimiter);
    let q = checkByte(opts.quote);
    if d == q || d == LF || d == CR || q == LF || q == CR { panic("csv: bad delimiter or quote"); }
    Writer { out: StrBuf.new(), tmp: StrBuf.new(), delim: d, quote: q, crlf: opts.crlf, n: 0, firstEmpty: false }
}

impl Writer {
    // field adds a field to the current row, quoted when it holds the
    // delimiter, a quote or a line break.
    fn field(ref self, view str s) { ref self.put(s.cstr(), s.len); }

    // value adds any value as a field, formatted as "{v}" would be.
    fn value<T>(ref self, view T v) {
        ref self.tmp.clear();
        core.fmt(ref self.tmp, v, "");
        ref self.put(self.tmp.rawData(), self.tmp.len());
    }

    // endRow ends the current row.
    fn endRow(ref self) {
        // a lone empty field would read back as a blank line
        if self.n == 1 && self.firstEmpty {
            ref self.out.writeByte(self.quote);
            ref self.out.writeByte(self.quote);
        }
        if self.crlf { ref self.out.writeByte(CR); }
        ref self.out.writeByte(LF);
        self.n = 0;
        self.firstEmpty = false;
    }

    // writeRow writes a whole row.
    fn writeRow(ref self, view List<str> fields) {
        for f in fields { ref self.field(f); }
        ref self.endRow();
    }

    fn len(view self) : int { self.out.len() }

    // str copies the text written so far.
    fn str(view self) : str { self.out.str() }

    // take returns the text written so far and empties the writer.
    fn take(ref self) : str { ref self.out.take() }

    // flush writes the text so far to f and empties the writer.
    fn flush(ref self, ref fs.File f) : void ! fs.IoError {
        let s = ref self.out.take();
        ref f.write(s)?;
    }

    priv fn put(ref self, *u8 p, int n) unsafe {
        if self.n > 0 { ref self.out.writeByte(self.delim); }
        self.n += 1;
        if n == 0 {
            if self.n == 1 { self.firstEmpty = true; }
            return;
        }
        let delim = self.delim;
        let quote = self.quote;
        var i = 0;
        while i < n {
            let c = p[i];
            if c == delim || c == quote || c == LF || c == CR { break; }
            i += 1;
        }
        if i == n {
            ref self.out.writeBytes(p, n);
            return;
        }
        ref self.out.writeByte(quote);
        var seg = 0;
        while i < n {
            if p[i] == quote {
                ref self.out.writeBytes(mem.offset(p, seg), i + 1 - seg);
                ref self.out.writeByte(quote);
                seg = i + 1;
            }
            i += 1;
        }
        ref self.out.writeBytes(mem.offset(p, seg), n - seg);
        ref self.out.writeByte(quote);
    }
}
