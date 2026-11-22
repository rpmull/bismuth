// An enum's fn format(view self, ref StrBuf b, str spec) is used by string
// interpolation as a struct's is; it used to be ignored for the generated
// text (Value.Str("x")).
enum Value {
    Int(int),
    Str(str),
    Nil,
}

impl Value {
    fn format(view self, ref StrBuf b, str spec) {
        match self {
            Int(n) => ref b.write("{n}"),
            Str(s) => ref b.write("<{s}>"),
            Nil => ref b.write("nil"),
        }
        if spec != "" { ref b.write(" [{spec}]"); }
    }
}

enum Dir { North, South }

impl Dir {
    fn format(view self, ref StrBuf b, str spec) {
        ref b.write(if self == Dir.North { "N" } else { "S" });
    }
}

struct Pair { Value a; Dir d; }

fn main() {
    let v = Value.Str("x");
    print("{v} {Value.Int(4)} {Value.Nil}");
    print("{v:hex}");
    print("{Dir.North}{Dir.South}");
    let p = Pair { a: Value.Int(9), d: Dir.South };
    print("{p}");
    var l = List<Value>();
    ref l.push(Value.Nil);
    ref l.push(Value.Int(1));
    print("{l}");
}
