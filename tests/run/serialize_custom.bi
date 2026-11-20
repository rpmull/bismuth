// core.serialize walks a value with code the compiler generates for its
// type, calling the methods of any writer struct: here one that prints an
// outline instead of JSON.
enum Kind { Small, Large }

struct Item {
    str          name;
    u8           count;
    f32          weight;
    Kind         kind;
    int?         note;
    (bool, char) flags;
    [2]i16       pair;
    u64          id;
    priv int     hidden = 1;
}

struct Outline {
    StrBuf out;
    int    depth;

    fn line(ref self, view str s) {
        ref self.out.writeRepeat(32, self.depth * 2);
        ref self.out.write(s);
        ref self.out.writeByte(10);
    }

    fn writeNull(ref self) { ref self.line("null"); }
    fn writeBool(ref self, bool b) { ref self.line("bool {b}"); }
    fn writeInt(ref self, int v) { ref self.line("int {v}"); }
    fn writeUint(ref self, u64 v) { ref self.line("uint {v}"); }
    fn writeFloat(ref self, f64 v, bool is32) { ref self.line("float {v} {is32 ? "f32" : "f64"}"); }
    fn writeStr(ref self, view str s) { ref self.line("str {s}"); }
    fn writeChar(ref self, char c) { ref self.line("char {c}"); }

    fn beginArray(ref self, int n) {
        ref self.line("array of {n}");
        self.depth += 1;
    }

    fn endArray(ref self) { self.depth -= 1; }

    fn beginObject(ref self, int n) {
        ref self.line("object of {n}");
        self.depth += 1;
    }

    fn endObject(ref self) { self.depth -= 1; }
    fn key(ref self, view str k) { ref self.line("{k}:"); }
}

fn main() {
    let List<Item> items = [
        Item { name: "apple", count: 3, weight: 0.5, kind: Kind.Small, note: null, flags: (true, 'x'), pair: [-1, 2], id: 18446744073709551615 },
        Item { name: "melon", count: 255, weight: 2.25, kind: Kind.Large, note: 7, flags: (false, 'y'), pair: [300, -300], id: 5 },
    ];
    var o = Outline { out: StrBuf.new(), depth: 0 };
    core.serialize(items, ref o);
    var m = Map<str, List<f64>>();
    ref m.set("only", [1.5, -2.0]);
    core.serialize(m, ref o);
    printRaw(ref o.out.take());
}
