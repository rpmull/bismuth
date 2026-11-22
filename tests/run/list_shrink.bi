// List.shrinkToFit gives back the room reserve grew beyond len() (#277)
fn main() {
    var List<str> xs = [];
    for i in 0..5 { ref xs.push("s{i}"); }
    print("{xs.len()} {xs.capacity() >= 5}");
    ref xs.shrinkToFit();
    print("{xs.len()} {xs.capacity()} {xs[4]}");
    ref xs.push("s5");
    print("{xs.len()} {xs[5]}");
    ref xs.clear();
    ref xs.shrinkToFit();
    print("{xs.len()} {xs.capacity()}");
    ref xs.push("again");
    print("{xs[0]}");
}
