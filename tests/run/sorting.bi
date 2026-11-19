// Sorting: every input shape the introsort distinguishes, with ints,
// strings (heap-owned, so moves must not lose or duplicate them) and
// structs sorted by a key lambda.

struct Item {
    str name;
    int key;
}

fn isSorted(view List<int> xs) : bool {
    var i = 1;
    while i < xs.len {
        if xs[i] < xs[i - 1] { return false; }
        i += 1;
    }
    true
}

fn checksum(view List<int> xs) : int {
    var s = 0;
    for x in xs { s = s * 31 + x; }
    s
}

fn shape(str name, int n, int kind) {
    var xs = List<int>.withCapacity(n);
    var u64 r = 12345;
    for i in 0..n {
        r = r * 6364136223846793005 + 1442695040888963407;
        let v = match kind {
            0 => int(r >> 40),             // random
            1 => i,                        // ascending
            2 => n - i,                    // descending
            3 => 7,                        // all equal
            4 => int(r >> 61),             // few distinct values
            _ => i % 2 == 0 ? i : n - i,   // organ pipe-ish
        };
        ref xs.push(v);
    }
    var sum = 0;
    for x in xs { sum += x; }
    ref xs.sort();
    var after = 0;
    for x in xs { after += x; }
    print("{name} n={n} sorted={isSorted(xs)} sum-kept={sum == after}");
}

fn main() {
    for n in [0, 1, 2, 3, 23, 24, 25, 129, 1000, 100000] {
        shape("random", n, 0);
    }
    shape("ascending", 50000, 1);
    shape("descending", 50000, 2);
    shape("equal", 50000, 3);
    shape("fewvalues", 50000, 4);
    shape("pipe", 50000, 5);

    // strings own heap memory: the sort only permutes them
    var words = List<str>();
    var u64 r = 99;
    for i in 0..3000 {
        r = r * 6364136223846793005 + 1442695040888963407;
        ref words.push("w{int(r >> 50)}");
    }
    ref words.sort();
    var ok = true;
    var i = 1;
    while i < words.len {
        if words[i] < words[i - 1] { ok = false; }
        i += 1;
    }
    print("strings sorted={ok} first={words[0]} last={words[words.len - 1]} count={words.len}");

    // structs by a key, descending, through sortByInPlace and sortBy
    var items = List<Item>();
    for k in 0..500 { ref items.push(Item { name: "item{k}", key: (k * 7919) % 503 }); }
    ref items.sortByInPlace((a, b) => a.key > b.key);
    print("items first={items[0].name}:{items[0].key} last={items[499].name}:{items[499].key}");
    let byName = items.sortBy((a, b) => a.name < b.name);
    print("byName first={byName[0].name} last={byName[499].name}");

    // a capturing comparator
    let pivot = 250;
    var ds = List<int>();
    for k in 0..1000 { ref ds.push((k * 37) % 1000); }
    ref ds.sortByInPlace((a, b) => (a - pivot).abs() < (b - pivot).abs() || ((a - pivot).abs() == (b - pivot).abs() && a < b));
    print("by distance: {ds[0]} {ds[1]} {ds[2]} {ds[3]} {ds[999]}");
    print("checksum {checksum(ds)}");
}
