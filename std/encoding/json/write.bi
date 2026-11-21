// Writer streams JSON text into a buffer. It places commas, and newlines
// and indentation when pretty, itself, so a document is written as a
// sequence of values, keys and container begins and ends:
//
//   var w = json.Writer.new();
//   ref w.beginObject(2);
//   ref w.key("name"); ref w.writeStr("ryan");
//   ref w.key("hp");   ref w.writeInt(100);
//   ref w.endObject();
//   let text = ref w.take();      // {"name":"ryan","hp":100}
//
// json.encode drives a Writer through code the compiler generates for the
// value's type (core.serialize).
struct Writer {
    priv StrBuf out;
    priv int indent;      // spaces per level; 0 is compact
    priv int depth;
    priv bool needComma;  // a value or member came before at this level
    priv bool afterKey;   // the next value follows its key on the same line
}

impl Writer {
    fn new() : Writer {
        Writer { out: StrBuf.withCapacity(256), indent: 0, depth: 0, needComma: false, afterKey: false }
    }

    fn pretty(int indent) : Writer {
        var w = Writer.new();
        w.indent = indent;
        w
    }

    // take returns the text written so far and empties the writer.
    fn take(ref self) : str {
        self.depth = 0;
        self.needComma = false;
        self.afterKey = false;
        ref self.out.take()
    }

    fn len(view self) : int { self.out.len() }

    // drain hands over the text written so far and keeps the writer's
    // place in the document, so a large document can be sent out in
    // pieces as it is written (a socket, a file) without being held whole.
    fn drain(ref self) : str { ref self.out.take() }

    priv fn newline(ref self) {
        ref self.out.writeByte(10);
        ref self.out.writeRepeat(32, self.depth * self.indent);
    }

    // before goes ahead of every value and key.
    priv fn before(ref self) {
        if self.afterKey {
            self.afterKey = false;
            return;
        }
        if self.needComma { ref self.out.writeByte(44); }
        if self.indent > 0 && self.depth > 0 { ref self.newline(); }
    }

    fn writeNull(ref self) {
        ref self.before();
        ref self.out.write("null");
        self.needComma = true;
    }

    fn writeBool(ref self, bool b) {
        ref self.before();
        ref self.out.write(b ? "true" : "false");
        self.needComma = true;
    }

    fn writeInt(ref self, int v) unsafe {
        ref self.before();
        if v < 0 {
            ref self.out.writeByte(45);
            decimalInto(~u64.wrap(v) + 1, ref self.out);
        } else {
            decimalInto(u64.wrap(v), ref self.out);
        }
        self.needComma = true;
    }

    fn writeUint(ref self, u64 v) unsafe {
        ref self.before();
        decimalInto(v, ref self.out);
        self.needComma = true;
    }

    // writeFloat writes the shortest text that reads back as v (as an f32
    // when is32). NaN and the infinities have no JSON form: they are null.
    fn writeFloat(ref self, f64 v, bool is32 = false) unsafe {
        ref self.before();
        if v != v || v > 1.7976931348623157e308 || v < -1.7976931348623157e308 {
            ref self.out.write("null");
        } else {
            writeShortestFloat(ref self.out, v, is32);
        }
        self.needComma = true;
    }

    fn writeStr(ref self, view str s) unsafe {
        ref self.before();
        quoteInto(ref self.out, core.strData(s), core.strLen(s));
        self.needComma = true;
    }

    fn writeChar(ref self, char c) {
        ref self.before();
        ref self.out.writeByte(34);
        let u = u32(c);
        if u < 32 || u == 34 || u == 92 {
            escapeByte(ref self.out, u8.wrap(u));
        } else {
            ref self.out.writeChar(c);
        }
        ref self.out.writeByte(34);
        self.needComma = true;
    }

    // writeRaw writes text that is already JSON, as one value.
    fn writeRaw(ref self, view str json) {
        ref self.before();
        ref self.out.write(json);
        self.needComma = true;
    }

    // beginArray starts an array; n, the element count, is a hint.
    fn beginArray(ref self, int n) {
        ref self.before();
        ref self.out.writeByte(91);
        self.depth += 1;
        self.needComma = false;
    }

    fn endArray(ref self) {
        self.depth -= 1;
        if self.indent > 0 && self.needComma { ref self.newline(); }
        ref self.out.writeByte(93);
        self.needComma = true;
    }

    // beginObject starts an object; n, the member count, is a hint.
    fn beginObject(ref self, int n) {
        ref self.before();
        ref self.out.writeByte(123);
        self.depth += 1;
        self.needComma = false;
    }

    fn endObject(ref self) {
        self.depth -= 1;
        if self.indent > 0 && self.needComma { ref self.newline(); }
        ref self.out.writeByte(125);
        self.needComma = true;
    }

    // key starts a member: the value written next is its value.
    fn key(ref self, view str k) unsafe {
        ref self.before();
        quoteInto(ref self.out, core.strData(k), core.strLen(k));
        ref self.out.writeByte(58);
        if self.indent > 0 { ref self.out.writeByte(32); }
        self.afterKey = true;
    }

    // value writes a whole Value.
    fn value(ref self, view Value v) {
        match v {
            Null => ref self.writeNull(),
            Bool(b) => ref self.writeBool(b),
            Int(i) => ref self.writeInt(i),
            Float(f) => ref self.writeFloat(f),
            Str(s) => ref self.writeStr(s),
            Array(items) => {
                ref self.beginArray(items.len);
                for x in items.asSlice() { ref self.value(x); }
                ref self.endArray();
            },
            Object(ms) => {
                ref self.beginObject(ms.len);
                for m in ms.asSlice() {
                    ref self.key(m.key);
                    ref self.value(m.value);
                }
                ref self.endObject();
            },
        }
    }
}

// quoteInto writes n bytes at p as a JSON string. Runs of bytes that need
// no escape are copied in one go; UTF-8 passes through as it is.
fn quoteInto(ref StrBuf b, *u8 p, int n) unsafe {
    ref b.writeByte(34);
    var start = 0;
    var i = 0;
    while i < n {
        let c = p[i];
        if c < 32 || c == 34 || c == 92 {
            if i > start { ref b.writeBytes(mem.offset(p, start), i - start); }
            escapeByte(ref b, c);
            start = i + 1;
        }
        i += 1;
    }
    if n > start { ref b.writeBytes(mem.offset(p, start), n - start); }
    ref b.writeByte(34);
}

fn escapeByte(ref StrBuf b, u8 c) unsafe {
    ref b.writeByte(92);
    if c == 34 || c == 92 { ref b.writeByte(c); return; }
    if c == 10 { ref b.writeByte(110); return; }
    if c == 13 { ref b.writeByte(114); return; }
    if c == 9 { ref b.writeByte(116); return; }
    if c == 8 { ref b.writeByte(98); return; }
    if c == 12 { ref b.writeByte(102); return; }
    let hex = core.strData("0123456789abcdef");
    ref b.write("u00");
    ref b.writeByte(hex[int(c >> 4)]);
    ref b.writeByte(hex[int(c & 15)]);
}
