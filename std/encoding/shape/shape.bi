// std.encoding.shape: the shape of a type as its serialized form sees it:
// a struct's field names in order, an enum's variant names, a list's
// element type, a fixed array's length, an integer's range. Editors,
// inspectors and schema writers use it to list what a type holds without
// a value of it.
//
//   let s = shape.of<Player>();
//   let root = s.root();                 // Kind.Struct
//   for i, name in root.names { print("{name}: {s.child(root, i).kind}"); }
//
// It reads the type through the code the compiler generates to decode it
// (core.deserialize), with a reader that answers from what it has learned
// so far, so it sees exactly what json.decode and yaml.decode see: the
// non-priv fields under their @serde names, skipped fields left out. A
// value of the type is never needed. Each enum and fixed-length array
// takes one more pass over the type, as the generated code tells its names
// or length only when a read fails.
//
// What the decoding code doesn't say is not in the shape: f32 and f64 are
// both Float, a struct's type name is not known (an enum's is), aliases
// (@serde(alias)) are listed as if they were more fields, and an enum
// lists its variants without data only.

// Kind is what a node holds.
enum Kind { Unknown, Bool, Int, Uint, Float, Str, Char, Struct, Map, List, Array, Enum }

// Node is one place in a type. Struct: names are the members' keys and
// children their nodes, in declaration order. Map, List and Array: one
// child, the value or element type (a Map's keys are str). Enum: names are
// the variants without data. Int: lo..=hi is its range. Array: len
// elements. nullable: the place is a T? of this.
struct Node {
    Kind kind = .Unknown;
    List<str> names = List<str>();
    List<int> children = List<int>();
    int lo = 0;
    int hi = 0;
    int len = 0;
    str typeName = "";
    bool nullable = false;
    priv bool done = false;
}

// Shape is a type's nodes; root() is the type itself.
struct Shape {
    List<Node> nodes = List<Node>();
    bool complete = false;

    fn root(view self) : Node { self.nodes[0] }

    // The i-th child of n (a struct's i-th member, the element of a list).
    fn child(view self, view Node n, int i) : Node { self.nodes[n.children[i]] }
}

// of describes T. complete is false only for a type the reader could not
// walk to its end (an internally tagged or untagged enum with data).
fn of<T>() : Shape {
    var r = ShapeReader {};
    ref r.nodes.push(Node {});
    var passes = 0;
    while passes < 4096 {
        passes += 1;
        ref r.restart();
        let res = core.deserialize<T>(ref r);
        let good = match res {
            Ok(v) => true,
            Err(e) => false,
        };
        if good { return Shape { nodes: r.nodes, complete: true }; }
        if !r.learned { break; }
    }
    Shape { nodes: r.nodes, complete: false }
}

// What a read inside an object or array is doing.
struct Frame {
    int node;
    int index = 0;      // the member or element being read
    bool probing = false;
}

// ShapeReader is the reader of() drives core.deserialize with: a value it
// has not seen yet it learns, and the passes after go further.
struct ShapeReader {
    List<Node> nodes = List<Node>();
    priv List<Frame> frames = List<Frame>();
    priv int cur = 0;          // the node the next read fills
    priv int tagNode = -1;     // an enum whose tag was just read
    priv int popped = -1;      // the array that just ended (for wrongLen)
    priv str curKey = "";
    bool learned = false;

    fn restart(ref self) {
        ref self.frames.clear();
        self.cur = 0;
        self.tagNode = -1;
        self.popped = -1;
        self.learned = false;
    }

    priv fn childOf(ref self, int n, int i) : int {
        while self.nodes[n].children.len() <= i {
            let k = self.nodes.len();
            ref self.nodes.push(Node {});
            ref self.nodes[n].children.push(k);
        }
        self.nodes[n].children[i]
    }

    priv fn setKind(ref self, Kind k) {
        if self.nodes[self.cur].kind == .Unknown { self.nodes[self.cur].kind = k; }
    }

    fn readNull(ref self) : bool {
        self.nodes[self.cur].nullable = true;
        false
    }
    fn readBool(ref self, ref bool out) : bool {
        ref self.setKind(.Bool);
        out = false;
        true
    }
    fn readInt(ref self, ref int out, int lo, int hi) : bool {
        ref self.setKind(.Int);
        self.nodes[self.cur].lo = lo;
        self.nodes[self.cur].hi = hi;
        out = lo > 0 ? lo : (hi < 0 ? hi : 0);
        true
    }
    fn readUint(ref self, ref u64 out) : bool {
        ref self.setKind(.Uint);
        out = 0;
        true
    }
    fn readFloat(ref self, ref f64 out) : bool {
        ref self.setKind(.Float);
        out = 0.0;
        true
    }
    fn readStr(ref self, ref str out) : bool {
        ref self.setKind(.Str);
        out = "";
        true
    }
    fn readChar(ref self, ref char out) : bool {
        ref self.setKind(.Char);
        out = ' ';
        true
    }
    fn readRaw(ref self, ref str out) : bool {
        out = "null";
        true
    }

    fn beginArray(ref self) : bool {
        ref self.setKind(.List);
        ref self.frames.push(Frame { node: self.cur });
        true
    }

    // A list gets one element (so its element type is read); a fixed
    // array, once wrongLen told its length, gets that many.
    fn more(ref self) : bool {
        let top = self.frames.len() - 1;
        let f = self.frames[top];
        let n = self.nodes[f.node];
        let want = n.kind == .Array ? n.len : 1;
        if f.index < want {
            self.frames[top].index += 1;
            self.cur = ref self.childOf(f.node, 0);
            return true;
        }
        ref self.frames.pop();
        self.popped = f.node;
        false
    }

    fn wrongLen(ref self, int n) : bool {
        if self.popped >= 0 && self.nodes[self.popped].kind != .Array {
            self.nodes[self.popped].kind = .Array;
            self.nodes[self.popped].len = n;
            self.learned = true;
        }
        false
    }

    fn beginObject(ref self) : bool {
        ref self.frames.push(Frame { node: self.cur });
        true
    }

    // The first member of an object it hasn't seen is a probe: the
    // generated code asks keyIs for every field name (a struct) or takes
    // key() (a map). After that it walks the names it learned.
    fn nextKey(ref self) : bool {
        let top = self.frames.len() - 1;
        let f = self.frames[top];
        let n = self.nodes[f.node];
        if n.kind == .Unknown && f.index == 0 && !f.probing {
            self.frames[top].probing = true;
            self.curKey = "";
            return true;
        }
        if n.kind == .Struct && f.index < n.names.len() {
            self.curKey = n.names[f.index];
            self.frames[top].index += 1;
            return true;
        }
        ref self.frames.pop();
        false
    }

    fn keyIs(ref self, view str name) : bool {
        if self.tagNode >= 0 {
            // an enum's variants, in order
            let t = self.tagNode;
            if self.nodes[t].done {
                if self.nodes[t].names.len() > 0 && self.nodes[t].names[0] == name {
                    self.tagNode = -1;
                    return true;
                }
                return false;
            }
            ref self.nodes[t].names.push(name);
            return false;
        }
        let top = self.frames.len() - 1;
        let f = self.frames[top];
        if f.probing {
            ref self.nodes[f.node].names.push(name);
            return false;
        }
        if name != self.curKey { return false; }
        self.cur = ref self.childOf(f.node, f.index - 1);
        true
    }

    // A map's key: its value is read next.
    fn key(ref self) : str {
        let top = self.frames.len() - 1;
        let f = self.frames[top];
        self.nodes[f.node].kind = .Map;
        self.frames[top].probing = false;
        self.frames[top].index = 1;
        self.cur = ref self.childOf(f.node, 0);
        "k"
    }

    // The value after a probe: the struct's names are known now.
    fn skipValue(ref self) : bool {
        let top = self.frames.len() - 1;
        if top >= 0 && self.frames[top].probing {
            self.frames[top].probing = false;
            self.nodes[self.frames[top].node].kind = .Struct;
        }
        true
    }

    fn missing(ref self, view str field) : bool { false }
    fn duplicate(ref self, view str field) : bool { false }
    fn unknownField(ref self) : bool { false }

    fn readTag(ref self) : bool {
        ref self.setKind(.Enum);
        self.tagNode = self.cur;
        true
    }

    fn badTag(ref self, view str enumName) : bool {
        let t = self.tagNode;
        if t >= 0 && !self.nodes[t].done {
            self.nodes[t].done = true;
            self.nodes[t].typeName = enumName;
            self.learned = true;
        }
        self.tagNode = -1;
        false
    }

    // what an enum with variants without data asks first
    fn peekKind(ref self) : int { 4 }
    fn mark(ref self) : int { 0 }
    fn reset(ref self, int m) { }
    fn findTag(ref self, view str tag) : bool { false }
    fn mismatched(ref self, str msg) { }
    fn ok(view self) : bool { true }
}
