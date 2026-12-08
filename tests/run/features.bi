enum LoadError { NotFound(str path), Empty, BadFormat }
enum GameError { from LoadError, Quit }

struct Item {
    str name;
    int cost;
    bool active;
}

struct SceneNode {
    str name;
    List<str> tags;
}

fn load(str path) : int ! LoadError {
    if path == "" { return LoadError.Empty; }
    if !path.endsWith(".png") { return LoadError.NotFound(path); }
    path.len
}

fn loadAll() : int ! GameError {
    let a = load("a.png")?;
    let b = load("bb.png")?;
    a + b
}

fn failing() : int ! GameError {
    let x = load("nope.txt")?;
    x
}

fn counter() {
    var n = 0;
    defer print("deferred, n = {n}");
    let add = (int k) => { n += k; };
    add(5);
    add(7);
    print("in counter n = {n}");
}

fn main() {
    var items = List<Item>();
    ref items.push(Item { name: "sword", cost: 30, active: true });
    ref items.push(Item { name: "shield", cost: 20, active: false });
    ref items.push(Item { name: "bow", cost: 25, active: true });
    let total = items.filter(x => x.active).map(x => x.cost).sum();
    print("total {total} of {items.len} items");
    let names = items.map(x => x.name);
    print("names {names}");
    let cheap = items.find(x => x.cost < 25);
    print("cheap {cheap?.name ?? "none"}");
    let byCost = items.sortBy((a, b) => a.cost < b.cost);
    print("sorted {byCost.map(x => x.name).join(", ")}");

    var scores = Map<str, int>();
    ref scores.set("ryan", 10);
    ref scores.set("alex", 7);
    ref scores.set("ryan", 12);
    print("ryan {scores.get("ryan") ?? 0} sam {scores.get("sam") ?? -1} len {scores.len}");

    print("loadAll {loadAll()}");
    match failing() {
        Ok(v) => print("ok {v}"),
        Err(e) => print("failed: {e}"),
    }
    print("or {failing().or(-1)}");
    print("empty {load("")}");

    counter();

    let v = vec3(1, 2, 3);
    let w = v * 2.0 + vec3(0, 1, 0);
    print("w {w} xz {v.xz} dot {dot(v, w)} len {vec3(3, 4, 0).length}");
    let rgba = vec4(v.zyx, 1.0);
    print("rgba {rgba:.1}");

    let tree = new SceneNode { name: "root", tags: ["a", "b"] };
    var holders = List<Shared<SceneNode>>();
    ref holders.push(tree);
    print("rc {tree.name} tags {tree.tags.len} refs {tree.refCount()} held {holders.len()}");

    let s = "  Hello, World  ";
    print("[{s.trim()}] upper {s.trim().toUpper()} parts {"a,b,,c".split(",")}");
    print("parse {"42".parseInt()} {"x1".parseInt()} {"2.5".parseFloat()}");
    let words = "the quick brown fox".split(" ");
    var longest = "";
    for w2 in words {
        if w2.len > longest.len { longest = w2; }
    }
    print("longest {longest}");
    var i = 0;
    while true {
        i += 1;
        if i % 2 == 0 { continue; }
        if i > 7 { break; }
        print("odd {i}");
    }
    let pair = (3, "three");
    let (num, word) = pair;
    print("pair {num} {word} {pair}");
    print("angle {90.deg} sin {sin(90.deg)} dur {1500.ms}");
}
