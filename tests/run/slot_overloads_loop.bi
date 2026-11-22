// A for loop over a type with several slot methods iterates through the
// one taking an int index, whichever is declared first (#349).
struct Prop { str key; Val val; }

enum Val { Null, Num(int n), Arr(List<Val>), Obj(List<Prop>) }

fn nullSlot() : *Val unsafe {
    let p = core.static<Val>("slot_overloads_loop.null");
    mem.write(p, 0, Val.Null);
    p
}

impl Val {
    fn slot(view self, view str key) : *Val unsafe {
        match self {
            Obj(ps) => {
                for i in 0..ps.len {
                    if ps[i].key == key { return mem.addr(ps[i].val); }
                }
                nullSlot()
            },
            _ => nullSlot(),
        }
    }

    fn slot(view self, int i) : *Val unsafe {
        match self {
            Arr(a) => mem.offset(a.asSlice().data(), core.checkIndex(i, a.len)),
            _ => nullSlot(),
        }
    }

    fn len(view self) : int {
        match self {
            Arr(a) => a.len,
            _ => 0,
        }
    }
}

fn main() {
    let v = Val.Obj([Prop { key: "a", val: Val.Arr([Val.Num(1), Val.Null, Val.Num(3)]) }]);
    for x in v["a"] { print("{x}"); }
    print("{v["a"][2]} {v["b"]} {v["a"].len()}");
}
