// Text handling: split, trim, replace, lowercase, counting words in a Map,
// and a bar chart drawn with `repeat`.
//
//   bic run wordcount.bi

fn clean(str word) : str -> word.trim().replace(".", "").replace(";", "").replace(",", "").toLower();

fn main() -> {
    let text = "The quick brown fox jumps over the lazy dog. The dog sleeps; the fox runs.";
    var counts = Map<str, int>();
    var total = 0;
    for raw in text.split(" ") {
        let w = clean(raw);
        if w.isEmpty() { continue; }
        let seen = counts.get(w) ?? 0;
        ref counts.set(w, seen + 1);
        total += 1;
    }
    print("{total} words, {counts.len} different");

    var longest = "";
    for w in counts.keys().sorted() {
        let n = counts.get(w) ?? 0;
        if n > 1 {
            let bar = "#".repeat(n);
            print("{w} {bar} {n}");
        }
        if w.len > longest.len { longest = w; }
    }
    print("longest word: {longest}");
    print("shouted: {clean("Hello, Bismuth.").toUpper()}");
}
