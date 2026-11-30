// Pull reads JSON as it arrives, in pieces of any size, and hands out its
// tokens one at a time without building the document: a pull parser for
// documents too large to hold, or that come over a socket a chunk at a time.
//
//   var p = json.Pull.new();
//   ref p.feed(chunk);                       // whatever bytes have come
//   loop {
//       match ref p.next() {
//           Ok(t) => match t {
//               NeedMore => break,           // feed more (or finish) and go on
//               End => ...,                  // the document is complete
//               Key(k) => ..., Str(s) => ..., Int(i) => ..., BeginObject => ..., ...
//           },
//           Err(e) => ...,                   // e.line(), e.col() as parse reports them
//       }
//   }
//   ref p.finish();                          // no more input is coming
//
// Pull.new(many: true) reads a stream of documents one after another
// (JSON Lines, or Docker's event stream), with End after each.
// The grammar is checked as tokens come: a token is handed out only once
// it is complete and valid, so a number split between two chunks waits
// for the next one.

enum Token {
    BeginObject,
    EndObject,
    BeginArray,
    EndArray,
    Key(str k),
    Str(str s),
    Int(int i),
    Float(f64 f),
    Bool(bool b),
    Null,
    NeedMore,   // the bytes so far end inside a token: feed more, or finish
    End,        // a whole document has been read
}

// what may come next
const P_VALUE = 0;        // a value (start of document, after ':' or ',' in an array)
const P_ARRAY_FIRST = 1;  // after '[': a value or ']'
const P_OBJECT_FIRST = 2; // after '{': a key or '}'
const P_KEY = 3;          // after ',' in an object: a key
const P_COLON = 4;        // after a key
const P_AFTER = 5;        // after a value: ',' or the container's end
const P_DONE = 6;         // the document has ended

struct Pull {
    priv List<u8> buf;
    priv int pos;          // bytes of buf consumed
    priv bool finished;
    priv bool many;
    priv int state;
    priv List<u8> stack;   // 123 for an object, 91 for an array
    priv int line;
    priv int col;
    priv bool failed;
    priv JsonError err;
}

impl Pull {
    fn new(bool many = false) : Pull {
        Pull {
            buf: List<u8>(), pos: 0, finished: false, many: many, state: P_VALUE, stack: List<u8>(),
            line: 1, col: 1, failed: false, err: JsonError.Syntax(1, 1, ""),
        }
    }

    priv fn compact(ref self) unsafe {
        if self.pos > 0 && self.pos * 2 >= self.buf.len {
            let rest = self.buf.len - self.pos;
            let p = self.buf.asSlice().data();
            memmove(p, mem.offset(p, self.pos), rest);
            ref self.buf.truncate(rest);
            self.pos = 0;
        }
    }

    // feed adds the next piece of the input.
    fn feed(ref self, view List<u8> chunk) unsafe {
        ref self.compact();
        ref self.buf.append(chunk);
    }

    // feedStr adds text.
    fn feedStr(ref self, view str text) unsafe {
        ref self.compact();
        let n = core.strLen(text);
        if n == 0 { return; }
        let cur = self.buf.len;
        ref self.buf.reserve(n);
        let p = self.buf.asSlice().data();
        core.memcpy(mem.offset(p, cur), core.strData(text), n);
        mem.write(mem.addr(self.buf), 0, List<u8>.fromRaw(p, cur + n, self.buf.capacity()));
    }

    // finish says no more input is coming: what is left must complete the document.
    fn finish(ref self) { self.finished = true; }

    // depth is how many objects and arrays are open.
    fn depth(view self) : int { self.stack.len }

    // buffered is how many bytes have been fed but not read yet.
    fn buffered(view self) : int { self.buf.len - self.pos }

    priv fn fail(ref self, str msg) : Token ! JsonError {
        self.failed = true;
        self.err = JsonError.Syntax(self.line, self.col, msg);
        self.err
    }

    // advance consumes n bytes of a token (no newlines in them).
    priv fn advance(ref self, int n) unsafe {
        let p = self.buf.asSlice().data();
        var k = 0;
        while k < n {
            if !isCont(p[self.pos + k]) { self.col += 1; }
            k += 1;
        }
        self.pos += n;
    }

    // afterValue moves on once a value has been read.
    priv fn afterValue(ref self) {
        self.state = self.stack.len == 0 ? P_DONE : P_AFTER;
    }

    // next reads the next token.
    fn next(ref self) : Token ! JsonError unsafe {
        if self.failed { return self.err; }
        let p = self.buf.asSlice().data();
        let n = self.buf.len;
        // whitespace
        while self.pos < n {
            let c = p[self.pos];
            if c == 10 {
                self.line += 1;
                self.col = 1;
            } else if c == 32 || c == 9 || c == 13 {
                self.col += 1;
            } else {
                break;
            }
            self.pos += 1;
        }
        if self.state == P_DONE {
            if !self.many {
                if self.pos < n { return ref self.fail("unexpected text after the document"); }
                return Token.End;
            }
            self.state = P_VALUE;
            return Token.End;
        }
        if self.pos >= n {
            if !self.finished { return Token.NeedMore; }
            if self.many && self.state == P_VALUE && self.stack.len == 0 { return Token.End; }
            return ref self.fail("unexpected end of input");
        }
        let c = p[self.pos];
        let st = self.state;
        if st == P_COLON {
            if c != 58 { return ref self.fail("expected ':' after the key"); }
            ref self.advance(1);
            self.state = P_VALUE;
            return ref self.next();
        }
        if st == P_AFTER {
            let top = self.stack[self.stack.len - 1];
            if c == 44 {
                ref self.advance(1);
                self.state = top == 123 ? P_KEY : P_VALUE;
                return ref self.next();
            }
            if (c == 125 && top == 123) || (c == 93 && top == 91) {
                ref self.advance(1);
                ref self.stack.pop();
                ref self.afterValue();
                return top == 123 ? Token.EndObject : Token.EndArray;
            }
            if top == 123 { return ref self.fail("expected ',' or '}'"); }
            return ref self.fail("expected ',' or ']'");
        }
        if st == P_OBJECT_FIRST || st == P_KEY {
            if c == 125 && st == P_OBJECT_FIRST {
                ref self.advance(1);
                ref self.stack.pop();
                ref self.afterValue();
                return Token.EndObject;
            }
            if c != 34 { return ref self.fail("expected a string key"); }
            let k = ref self.string(p, n)?;
            if k == null { return Token.NeedMore; }
            self.state = P_COLON;
            return Token.Key(k);
        }
        // a value (or ']' right after '[')
        if c == 93 && st == P_ARRAY_FIRST {
            ref self.advance(1);
            ref self.stack.pop();
            ref self.afterValue();
            return Token.EndArray;
        }
        if c == 123 || c == 91 {
            if self.stack.len >= MAX_DEPTH { return ref self.fail("nesting deeper than {MAX_DEPTH}"); }
            ref self.advance(1);
            ref self.stack.push(c);
            self.state = c == 123 ? P_OBJECT_FIRST : P_ARRAY_FIRST;
            return c == 123 ? Token.BeginObject : Token.BeginArray;
        }
        if c == 34 {
            let s = ref self.string(p, n)?;
            if s == null { return Token.NeedMore; }
            ref self.afterValue();
            return Token.Str(s);
        }
        if c == 45 || isDigit(c) {
            // the number runs to a delimiter, which must have come
            var e = self.pos;
            while e < n && !isDelim(p[e]) { e += 1; }
            if e == n && !self.finished { return Token.NeedMore; }
            var r = Reader.raw(mem.offset(p, self.pos), e - self.pos);
            let v = ref r.parseNumber();
            if !r.ok() || r.offset() != e - self.pos {
                return ref self.fail(r.ok() ? "invalid number" : messageOf(r.error()));
            }
            ref self.advance(e - self.pos);
            ref self.afterValue();
            match v {
                Int(i) => { return Token.Int(i); },
                Float(f) => { return Token.Float(f); },
                _ => { return Token.Null; },
            }
        }
        // true, false, null
        var word = "";
        var tok = Token.Null;
        if c == 116 {
            word = "true";
            tok = Token.Bool(true);
        } else if c == 102 {
            word = "false";
            tok = Token.Bool(false);
        } else if c == 110 {
            word = "null";
        } else if c >= 32 && c < 127 {
            return ref self.fail("unexpected character '{char(u32(c))}'");
        } else {
            return ref self.fail("unexpected byte 0x{c:02x}");
        }
        let wn = word.len();
        let have = n - self.pos < wn ? n - self.pos : wn;
        if memcmp(mem.offset(p, self.pos), core.strData(word), have) != 0 { return ref self.fail("invalid literal (expected {word})"); }
        if have < wn {
            if !self.finished { return Token.NeedMore; }
            return ref self.fail("invalid literal (expected {word})");
        }
        if self.pos + wn < n && !isDelim(p[self.pos + wn]) { return ref self.fail("invalid literal (expected {word})"); }
        if self.pos + wn == n && !self.finished && self.stack.len == 0 { return Token.NeedMore; }
        ref self.advance(wn);
        ref self.afterValue();
        tok
    }

    // string reads the string at pos once its closing quote has come
    // (null before that).
    priv fn string(ref self, *u8 p, int n) : str? ! JsonError unsafe {
        var e = self.pos + 1;
        while e < n {
            let c = p[e];
            if c == 34 { break; }
            if c == 92 { e += 1; }
            e += 1;
        }
        if e >= n {
            if !self.finished { return null; }
            self.failed = true;
            self.err = JsonError.Syntax(self.line, self.col, "unterminated string");
            return self.err;
        }
        var r = Reader.raw(mem.offset(p, self.pos), e + 1 - self.pos);
        var s = "";
        if !ref r.readStr(ref s) {
            let ep = r.error();
            self.failed = true;
            self.err = JsonError.Syntax(self.line, self.col + ep.col() - 1, messageOf(ep));
            return self.err;
        }
        ref self.advance(e + 1 - self.pos);
        s
    }
}

// messageOf is an error's message without its position.
fn messageOf(view JsonError e) : str {
    match e {
        Syntax(l, c, m) => m,
        Mismatch(l, c, m) => m,
    }
}

fn isDelim(u8 c) : bool { c == 32 || c == 10 || c == 13 || c == 9 || c == 44 || c == 93 || c == 125 || c == 58 }
