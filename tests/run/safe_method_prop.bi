// x?.name where name is a zero-argument method read as a property
// (List.len, a struct's own method): it runs only when x has a value and
// gives a nullable result, exactly like x?.name().

struct Box {
    int w;
    int h;
}

impl Box {
    fn area(self) : int { self.w * self.h }
    fn label(self) : str { "{self.w}x{self.h}" }
}

fn mk(bool empty) : List<int>? {
    if empty { return List<int>(); }
    [1]
}

fn mkBox(bool none) : Box? {
    if none { return null; }
    Box { w: 2, h: 3 }
}

fn main() {
    print("{mk(true)?.len ?? -1} {mk(false)?.len ?? -1}");
    print("{mk(true)?.len() ?? -1} {mk(false)?.len() ?? -1}");

    let g = mk(true);
    print("{g?.len ?? -1} {g == null}");
    let h = mk(false);
    print("{h?.len ?? -1} {h?.len() ?? -1}");
    let List<int>? n = null;
    print("{n?.len ?? -1} {n?.len() ?? -1} {n == null}");
    print("{g?.len} {h?.len} {n?.len}");

    var m = Map<str, List<int>>();
    ref m.set("a", [1, 2, 3]);
    ref m.set("b", List<int>());
    let copied = m.clone();
    print("{copied.get("a")?.len ?? -1} {copied.get("b")?.len ?? -1} {copied.get("z")?.len ?? -1}");
    print("{copied.get("b")?.len() ?? -1}");

    let b = mkBox(false);
    let nb = mkBox(true);
    print("{b?.area ?? -1} {nb?.area ?? -1} {b?.area() ?? -1}");
    print("{b?.label ?? "none"} {nb?.label ?? "none"}");
}
