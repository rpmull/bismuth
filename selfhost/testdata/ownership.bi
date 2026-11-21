// Ownership corner cases: early exits with live locals, temporaries
// borrowed by view parameters, self-assignment and reassigned parameters.

struct Bag {
    List<str> items;
    List<List<int>> groups;

    fn add(ref self, str s) { ref self.items.push(s); }
    fn count(view self) : int { self.items.len() }
}

fn bag(int n) : Bag {
    var b = Bag { items: List<str>(), groups: List<List<int>>() };
    var i = 0;
    while i < n {
        ref b.add("item{i}");
        ref b.groups.push([i, i * i]);
        i += 1;
    }
    b
}

fn total(view Bag b) : int {
    var t = 0;
    for g in b.groups { for x in g { t += x; } }
    t
}

fn firstLong(view List<str> xs, int min) : str {
    var i = 0;
    while i < xs.len() {
        let keep = xs[i];
        let copy = bag(3);
        if keep.len() >= min { return keep; }
        if copy.count() > 100 { break; }
        i += 1;
    }
    "none"
}

fn grow(Bag b, int extra) : Bag {
    var k = 0;
    while k < extra {
        ref b.add("x");
        k += 1;
    }
    b = bag(b.count() + 1);
    b
}

fn pick(bool first) : List<int> {
    let List<int> a = [1, 2, 3];
    let List<int> b = [4, 5];
    if first { return a; }
    b
}

fn nested(int n) : int {
    var found = -1;
    var i = 0;
    while i < n {
        let outer = bag(i);
        var j = 0;
        while j < i {
            let inner = [j, i];
            if inner[0] + inner[1] == 7 {
                found = i * 10 + j;
                break;
            }
            j += 1;
        }
        if found >= 0 { break; }
        i += 1;
    }
    found
}

fn main() {
    print("total {total(bag(5))} count {bag(4).count()}");
    var b = bag(3);
    b.groups = b.groups;
    b.items[0] = b.items[1];
    b.groups[0] = b.groups[2];
    print("{b.items[0]} {b.groups[0][1]} {b.count()} {total(b)}");
    print(firstLong(["a", "bb", "ccc", "dddd"], 3));
    print(firstLong(["a"], 3));
    let g = grow(b, 2);
    print("grow {g.count()} b {b.count()}");
    print("pick {pick(true).len()} {pick(false).len()} {pick(false)[1]}");
    print("nested {nested(10)}");
    var acc = List<Bag>();
    var r = 0;
    while r < 200 {
        ref acc.push(bag(r % 7));
        if acc.len() > 5 { ref acc.truncate(2); }
        r += 1;
    }
    var sum = 0;
    for x in acc { sum += total(x); }
    print("acc {acc.len()} {sum}");
}
