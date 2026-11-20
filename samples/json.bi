// JSON with `import std.encoding.json`: parse and walk a document, and
// turn structs into JSON and back.
//
//   bic run json.bi

import std.encoding.json;

struct Score {
    str  name;
    int  points;
    str? team;
}

fn main() {
    let text = "[\{\"name\": \"ryan\", \"points\": 120, \"team\": \"red\"\}, \{\"name\": \"alex\", \"points\": 340\}, \{\"name\": \"sam\", \"points\": 95, \"team\": \"blue\"\}]";

    // as a Value: index by key and position, ask for the type you expect
    let doc = json.parse(text).expect("parse");
    var total = 0;
    for entry in doc { total += entry["points"].int() ?? 0; }
    print("{doc.len()} scores, {total} points, first by {doc[0]["name"].str() ?? "?"}");

    // as structs: a missing T? field is null
    var scores = json.decode<List<Score>>(text).expect("decode");
    ref scores.sortByInPlace((a, b) => a.points > b.points);
    for s in scores { print("{s.name}: {s.points} ({s.team ?? "no team"})"); }
    print(json.encode(scores[0]));
    print(json.encodePretty(scores));
}
