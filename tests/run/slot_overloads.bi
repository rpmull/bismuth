// A type with two slot methods: the index's type picks one, so g[0] and
// g["c"] both work. for loops go through the first (with len).
struct Grid {
    List<int> cells;

    fn slot(view self, int i) : *int unsafe { mem.offset(self.cells.asSlice().data(), core.checkIndex(i, self.cells.len)) }

    fn slot(view self, view str name) : *int {
        var i = 0;
        if name == "b" { i = 1; }
        if name == "c" { i = 2; }
        self.slot(i)
    }

    fn len(view self) : int { self.cells.len }
}

fn main() {
    var g = Grid { cells: [10, 20, 30] };
    print("{g[0]} {g["b"]} {g[2]}");
    g["c"] = 33;
    g[0] = 11;
    let i = 1;
    let key = "a";
    print("{g[i]} {g[key]} {g["c"]}");
    var sum = 0;
    for x in g { sum += x; }
    print("sum {sum}");
}
