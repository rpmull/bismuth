// List.drain(a, b): removes [a, b), returns those elements in order and
// moves the rest down; elements that own memory are moved without a copy.
fn main() {
    var List<int> xs = [0, 1, 2, 3, 4, 5, 6, 7];
    let mid = ref xs.drain(2, 5);
    print("{mid} {xs}");
    let none = ref xs.drain(1, 1);
    print("{none} {none.len()} {xs}");
    let head = ref xs.drain(0, 2);
    let tail = ref xs.drain(1, xs.len());
    print("{head} {tail} {xs}");
    let all = ref xs.drain(0, xs.len());
    print("{all} {xs} {xs.isEmpty()}");

    var List<str> words = [];
    for i in 0..10 { ref words.push("word {i}"); }
    let taken = ref words.drain(3, 7);
    ref words.push("after");
    print("{taken} {words}");
    var List<List<int>> nested = [[1], [2, 2], [3, 3, 3]];
    let first = ref nested.drain(0, 1);
    print("{first} {nested}");
}
