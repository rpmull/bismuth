import std.encoding.json;

// JSON: builds a document of 60,000 records as text, then parses it,
// walks it and writes it back, five times over.
struct Item {
    int id;
    str name;
    f64 score;
    bool active;
    List<int> tags;
}

fn main() {
    var items = List<Item>.withCapacity(60000);
    for i in 0..60000 {
        var List<int> tags = [i % 7, i % 11, i % 13];
        ref items.push(Item {
            name: "item-{i}",
            id: i,
            score: f64(i) * 0.25,
            active: i % 3 == 0,
            tags: tags,
        });
    }
    let text = json.encode(items);
    var total = 0;
    var f64 scores = 0.0;
    var outLen = 0;
    for round in 0..5 {
        let doc = json.parse(text).expect("the document parses");
        for it in doc.items() {
            total += it["id"].int() ?? 0;
            scores += it["score"].float() ?? 0.0;
            for t in it["tags"].items() { total += t.int() ?? 0; }
            if it["active"].bool() ?? false { total += (it["name"].str() ?? "").len(); }
        }
        outLen += json.stringify(doc).len();
        let back = json.decode<List<Item>>(text).expect("the document decodes");
        total += back.len() + back[back.len() - 1].tags[2];
    }
    print("{text.len()} {total} {scores:.2} {outLen}");
}
