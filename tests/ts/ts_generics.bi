// bic ts: generic structs and enums are declared once over their type
// parameters and referred to with their type arguments; a type alias
// can name an instance. Types from the program's other modules come in
// module order, and those a marked type refers to are declared too.
import std.encoding.json;
import tsmods.geo;

// One page of a listing.
@ts
struct Page<T> {
    List<T> items;
    int total;
    // The cursor of the next page, if any.
    @serde(skipIfNull) str? next;
}

@ts
struct Pair<A, B> {
    A first;
    B second;
    List<(A, B)> zipped;
    Map<str, B> byName;
}

@ts
struct Located<T> {
    @serde(flatten) T item;
    geo.Point at;
    geo.Unit unit;
}

@ts
type PointPage = Page<geo.Point>;

@ts
struct Search {
    PointPage points;
    Page<Pair<str, int?>> pairs;
    Located<geo.Point> centre;
}

fn main() {
    var pts = List<geo.Point>();
    ref pts.push(geo.Point { lat: 1.5, lon: -2.0 });
    var pairs = List<Pair<str, int?>>();
    var zipped = List<(str, int?)>();
    ref zipped.push(("a", null));
    var byName = Map<str, int?>();
    ref byName.set("b", 2);
    ref pairs.push(Pair<str, int?> { first: "x", second: null, zipped: zipped, byName: byName });
    let s = Search {
        points: Page<geo.Point> { items: pts, total: 1, next: "p2" },
        pairs: Page<Pair<str, int?>> { items: pairs, total: 1, next: null },
        centre: Located<geo.Point> { item: geo.Point { lat: 0.0, lon: 0.0 }, at: geo.Point { lat: 3.0, lon: 4.0 }, unit: geo.Unit.Feet },
    };
    print("Search = {json.encode(s)}");
    print("Page<string> = {json.encode(Page<str> { items: List<str>(), total: 0, next: null })}");
}
