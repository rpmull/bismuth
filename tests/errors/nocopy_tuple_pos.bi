// Copying a tuple that holds a struct with drop but no clone is reported
// at the copy, not inside the standard library where its glue was
// lowered (#191).
// error: nocopy_tuple_pos.bi:13:9: error: cannot copy a value of type Res
// error: nocopy_tuple_pos.bi:15:20: error: cannot copy a value of type Res
struct Res {
    str name;
    fn drop(ref self) { }
}

fn main() {
    var l = List<(Res, int)>();
    for (r, i) in l { print(r.name); }
    let t = (Res { name: "t" }, 1);
    let (tr, ti) = t;
    print(tr.name);
}
