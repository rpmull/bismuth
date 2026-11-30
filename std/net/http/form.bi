// Typed query strings and forms: decodeForm reads "a=1&b=x" into a struct,
// field by name, each value parsed as its field's type, as serde's
// urlencoded format does. The compiler walks the type (core.deserialize)
// and FormReader answers it from the decoded pairs.
//
//   struct Page { int page = 1; int size = 20; str? q; List<int> ids = []; }
//   let p = req.queryAs<Page>()?;        // "?page=3&q=hi&ids=4,5"
//
// A missing field takes its default value (a T? field null), other missing
// fields are FormError.Missing; a key given twice is FormError.Duplicate;
// a value that does not parse as its field's type is FormError.Invalid.
// Numbers are decimal, bools are true/false/1/0/on/off/yes/no, an enum
// is its variant's name, a List<T> is comma-separated values ("ids=4,5"),
// and an empty value of a T? field is null. Keys the struct has no field
// for are skipped. Nested structs are not supported.

enum FormError {
    Missing(str field),
    Duplicate(str field),
    Invalid(str field, str message),
    Unsupported(str what),
}

impl FormError {
    fn message(view self) : str {
        match self {
            Missing(f) => "missing field \"{f}\"",
            Duplicate(f) => "field \"{f}\" given twice",
            Invalid(f, m) => "field \"{f}\": {m}",
            Unsupported(w) => "unsupported: {w}",
        }
    }
}

// decodeForm decodes an application/x-www-form-urlencoded text (a query
// string or a form body) into a T.
fn decodeForm<T>(view str text) : T ! FormError unsafe {
    var r = FormReader.of(parseQuery(text));
    var res = core.deserialize<T>(ref r);
    let p = formOkAt(res);
    if !r.ok() || mem.isNull(p) { return r.error(); }
    // move the value out of the result rather than copy it
    let v = mem.read(p, 0);
    mem.forget(mem.take(res));
    v
}

unsafe fn formOkAt<T, E>(view (T ! E) res) : *T {
    match res {
        Ok(v) => mem.addr(v),
        Err(e) => mem.null<T>(),
    }
}

// FormReader is what core.deserialize reads a form through: one object
// whose members are the pairs, with string values parsed as asked.
struct FormReader {
    priv List<Header> pairs;
    priv int at;            // the pair being read, -1 before the first
    priv int depth;         // 0 outside, 1 in the object, 2 in a list value
    priv List<str> items;   // a list value's items
    priv int item;
    priv str cur;           // what keyIs compares: the key, or a tag
    priv bool failed;
    priv FormError err;
}

impl FormReader {
    fn of(List<Header> pairs) : FormReader {
        FormReader { pairs: pairs, at: -1, depth: 0, items: List<str>(), item: -1, cur: "", failed: false, err: FormError.Unsupported("") }
    }

    fn ok(view self) : bool { !self.failed }
    fn error(view self) : FormError { self.err }

    priv fn fail(ref self, FormError e) : bool {
        if !self.failed {
            self.failed = true;
            self.err = e;
        }
        false
    }

    priv fn field(view self) : str { self.at >= 0 && self.at < self.pairs.len ? self.pairs[self.at].name : "" }

    // value is the text being read: a pair's value, or a list item.
    priv fn value(view self) : str {
        if self.depth == 2 { return self.item >= 0 && self.item < self.items.len ? self.items[self.item] : ""; }
        self.at >= 0 && self.at < self.pairs.len ? self.pairs[self.at].value : ""
    }

    priv fn invalid(ref self, str what) : bool {
        let f = self.field();
        let v = self.value();
        ref self.fail(FormError.Invalid(f, "\"{v}\" is not {what}"))
    }

    fn readNull(ref self) : bool { !self.failed && self.depth >= 1 && self.value().isEmpty() }

    fn readBool(ref self, ref bool out) : bool {
        if self.failed { return false; }
        let v = self.value().toLower();
        if v == "true" || v == "1" || v == "on" || v == "yes" {
            out = true;
            return true;
        }
        if v == "false" || v == "0" || v == "off" || v == "no" {
            out = false;
            return true;
        }
        ref self.invalid("a bool")
    }

    fn readInt(ref self, ref int out, int lo, int hi) : bool {
        if self.failed { return false; }
        let v = self.value().trim();
        let n = parseDecimal(v);
        if n == null { return ref self.invalid("an integer"); }
        if n < lo || n > hi {
            let f = self.field();
            return ref self.fail(FormError.Invalid(f, "{n} is out of range {lo}..={hi}"));
        }
        out = n;
        true
    }

    fn readUint(ref self, ref u64 out) : bool {
        if self.failed { return false; }
        let v = self.value().trim();
        if v.isEmpty() || v.len > 20 { return ref self.invalid("an unsigned integer"); }
        var u64 m = 0;
        var i = 0;
        while i < v.len {
            let c = v.byteAt(i);
            if c < 48 || c > 57 { return ref self.invalid("an unsigned integer"); }
            let d = u64(c - 48);
            if m > (18446744073709551615 - d) / 10 { return ref self.invalid("an unsigned integer in range"); }
            m = m * 10 + d;
            i += 1;
        }
        out = m;
        true
    }

    fn readFloat(ref self, ref f64 out) : bool {
        if self.failed { return false; }
        let v = self.value().trim();
        if v.isEmpty() { return ref self.invalid("a number"); }
        match v.parseFloat() {
            Ok(f) => {
                out = f;
                true
            },
            Err(e) => ref self.invalid("a number"),
        }
    }

    fn readStr(ref self, ref str out) : bool {
        if self.failed { return false; }
        if self.depth == 0 { return ref self.fail(FormError.Unsupported("a form decodes into a struct")); }
        out = self.value();
        true
    }

    fn readChar(ref self, ref char out) : bool {
        if self.failed { return false; }
        let v = self.value();
        if v.charCount() != 1 { return ref self.invalid("one character"); }
        for c in v.chars() { out = c; }
        true
    }

    // beginArray starts a list value: its comma-separated items.
    fn beginArray(ref self) : bool {
        if self.failed { return false; }
        if self.depth != 1 { return ref self.fail(FormError.Unsupported("lists inside lists")); }
        let v = self.value();
        self.items = v.isEmpty() ? List<str>() : v.split(",");
        self.item = -1;
        self.depth = 2;
        true
    }

    fn more(ref self) : bool {
        if self.failed { return false; }
        if self.depth == 2 {
            self.item += 1;
            if self.item < self.items.len { return true; }
            self.depth = 1;
            return false;
        }
        false
    }

    fn wrongLen(ref self, int want) : bool {
        let f = self.field();
        ref self.fail(FormError.Invalid(f, "expected {want} comma-separated values"))
    }

    // beginObject starts the form itself; values cannot be objects.
    fn beginObject(ref self) : bool {
        if self.failed { return false; }
        if self.depth != 0 { return ref self.fail(FormError.Unsupported("nested structs in a form")); }
        self.depth = 1;
        self.at = -1;
        true
    }

    fn nextKey(ref self) : bool {
        if self.failed { return false; }
        self.at += 1;
        if self.at < self.pairs.len {
            self.cur = self.pairs[self.at].name;
            return true;
        }
        self.depth = 0;
        false
    }

    fn keyIs(view self, view str name) : bool { self.cur == name }

    fn key(view self) : str { self.cur }

    fn skipValue(ref self) : bool { !self.failed }

    fn missing(ref self, view str field) : bool { ref self.fail(FormError.Missing(field)) }

    fn duplicate(ref self, view str field) : bool { ref self.fail(FormError.Duplicate(field)) }

    // readTag reads an enum variant's name; keyIs tests it.
    fn readTag(ref self) : bool {
        if self.failed { return false; }
        self.cur = self.value();
        true
    }

    fn badTag(ref self, view str enumName) : bool { ref self.invalid("a {enumName}") }
}

// parseDecimal reads an optionally signed decimal integer, null if s is
// not one (or does not fit in an int).
fn parseDecimal(view str s) : int? {
    if s.isEmpty() || s.len > 20 { return null; }
    var i = 0;
    var neg = false;
    if s.byteAt(0) == 45 || s.byteAt(0) == 43 {
        neg = s.byteAt(0) == 45;
        i = 1;
    }
    if i >= s.len { return null; }
    var u64 m = 0;
    while i < s.len {
        let c = s.byteAt(i);
        if c < 48 || c > 57 { return null; }
        let d = u64(c - 48);
        if m > (9223372036854775808 - d) / 10 { return null; }
        m = m * 10 + d;
        i += 1;
    }
    if !neg && m > 9223372036854775807 { return null; }
    if neg && m == 9223372036854775808 { return -9223372036854775807 - 1; }
    let v = int(i64.wrap(m));
    neg ? -v : v
}
