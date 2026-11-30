struct Base {
    int id;
    virtual fn tag(view self) : str { "base" }
}

struct Sub : Base {
    vec4 vec;
    fn tag(view self) : str { "sub" }
}

struct Holder {
    str name;
    fn drop(ref self) {}
}

type Small = u8 in 0..=100;
type Neg = i32 in -10..=-1;

const C_BOOL_INT = int(true);
const C_NOT_U64 = ~u64(0);

fn resetBase(ref Base b) : str {
    let taken = mem.take(ref b);
    b = Base { id: 9 };
    taken.tag()
}

fn blockMove(bool flag) : str {
    let out = if flag {
        let h = Holder { name: "ok" };
        let copyName = "{h.name}";
        copyName
    } else {
        "no"
    };
    out
}

fn main() {
    // 1. Polymorphic struct reassign after mem.take restores vtable.
    var b = Sub { id: 7, vec: vec4(1.0) };
    let oldTag = resetBase(ref b);
    print("poly: {oldTag} {b.tag()} {b.id}");

    // 2. parallel for over temporary array literal.
    var psum = 0;
    parallel for x in [10, 20, 30, 40] reduce (+) psum = 0 {
        psum += x;
    }
    print("parfor: {psum}");

    // 3. Const int(true) and ~u64(0).
    print("consts: {C_BOOL_INT} {C_NOT_U64 == u64.max}");

    // 4. Ranged conversions & wrap/clamp/check with negative range + unsigned input.
    let big = u64(500);
    let nc = Neg.clamp(big);
    let nk = Neg.check(big);
    let sc = Small.clamp(big);
    let sk = Small.check(u64(42)).or(Small(0));
    print("ranged: {nc} {nk.isErr()} {sc} {sk}");

    // 5. Aligned derived struct (vec4 -> 16B aligned) inside Shared<Base> type test.
    let Shared<Base> sb = new Sub { id: 12, vec: vec4(3.0) };
    print("shared is Sub: {sb is Sub} {sb.id}");

    // 6. Nested scope local move in expression result.
    print("blockMove: {blockMove(true)} {blockMove(false)}");
}
