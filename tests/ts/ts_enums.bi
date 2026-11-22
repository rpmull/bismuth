// bic ts: enums. Enums without data are unions of their (renamed)
// variants' names; enums with data are tagged unions tagged as
// std.encoding.json tags them: externally ({"Name": data}), internally
// (tag:), adjacently (tag: and content:) or not at all (untagged), with
// one unnamed value as itself, named values as an object and several
// unnamed values as a tuple. Std enums (Result, Weekday) are written in
// place; a type with its own serialize method is unknown or its
// @ts(as: ...); generic enums take their type parameters along.
import std.encoding.json;
import std.time;

@ts
enum Role { Admin, Member, Guest }

// What a host is doing.
@ts
@serde(renameAll: "kebab-case")
enum HostState {
    // Up and serving.
    Online,
    GoingDown,
    @serde(rename: "gone") Offline,
    @serde(other) Unknown,
}

// A shape, externally tagged.
@ts
enum Shape {
    // A circle by its radius.
    Circle(f64 radius),
    Rect(f64 w, f64 h),
    Point(f64, f64),
    Id(int),
    Nothing,
}

// Where a host is; not marked, but Event needs it.
struct Place {
    str zone;
    int rack;
}

@ts
@serde(tag: "type")
enum Event {
    Joined(str host, int at),
    Moved(Place),
    Labels(Map<str, str>),
    Ping,
}

// A variant's values take @serde and @ts attributes as fields do; a
// variant marked @ts(skip) is left out of the declaration.
@ts
@serde(tag: "kind")
enum Note {
    Text(@serde(rename: "body") str text, @serde(skipIfNull) str? author, @ts(as: "`#$\{string\}`") str color, @serde(skip) int cache),
    Ext(@ts(optional) int? n, @serde(skipIfEmpty) List<str> tags),
    @ts(skip) Internal(int secret),
}

@ts
enum Wrap {
    Stamp(@ts(as: "string") Money),
    Both(@serde(rename: "label") str name, @ts(as: "number") Opaque o),
}

@ts
@serde(tag: "t", content: "c", renameAll: "snake_case")
enum Reply {
    Text(str),
    Moved(str from, str to),
    Pair(int, int),
    NoContent,
}

@ts
@serde(untagged)
enum Value {
    Num(f64),
    Words(List<str>),
    Named(str name),
    Missing,
}

@ts
enum Maybe<T> {
    Just(T),
    Nothing,
}

// Money is written by its own serialize method, as a string.
@ts(as: "string")
struct Money {
    int cents;

    fn serialize<W>(view self, ref W w) { ref w.writeStr("{self.cents} cents"); }
}

struct Opaque {
    int x;

    fn serialize<W>(view self, ref W w) { ref w.writeInt(self.x); }
}

@ts
struct Report {
    Role role;
    HostState state;
    Maybe<Shape> best;
    List<Maybe<int>> scores;
    int ! str outcome;
    time.Weekday day;
    Money price;
    Opaque blob;
    json.Value anything;
}

fn outcome(bool ok) : int ! str {
    if ok { return 7; }
    "failed"
}

fn main() {
    print("Role = {json.encode(Role.Guest)}");
    print("HostState = {json.encode(HostState.GoingDown)}");
    print("HostState = {json.encode(HostState.Offline)}");
    print("HostState = {json.encode(HostState.Unknown)}");
    print("Shape = {json.encode(Shape.Circle(2.0))}");
    print("Shape = {json.encode(Shape.Rect(1.0, 2.0))}");
    print("Shape = {json.encode(Shape.Point(1.0, 2.0))}");
    print("Shape = {json.encode(Shape.Id(4))}");
    print("Shape = {json.encode(Shape.Nothing)}");
    print("Event = {json.encode(Event.Joined("alpha", 3))}");
    print("Event = {json.encode(Event.Moved(Place { zone: "eu", rack: 4 }))}");
    var labels = Map<str, str>();
    ref labels.set("zone", "eu");
    print("Event = {json.encode(Event.Labels(labels))}");
    print("Event = {json.encode(Event.Ping)}");
    print("Note = {json.encode(Note.Text("t", null, "#fff", 3))}");
    print("Note = {json.encode(Note.Text("t", "ann", "#000", 3))}");
    print("Note = {json.encode(Note.Ext(null, List<str>()))}");
    print("Note = {json.encode(Note.Ext(2, ["a"]))}");
    print("Wrap = {json.encode(Wrap.Stamp(Money { cents: 3 }))}");
    print("Wrap = {json.encode(Wrap.Both("w", Opaque { x: 1 }))}");
    print("Reply = {json.encode(Reply.Text("hi"))}");
    print("Reply = {json.encode(Reply.Moved("a", "b"))}");
    print("Reply = {json.encode(Reply.Pair(1, 2))}");
    print("Reply = {json.encode(Reply.NoContent)}");
    print("Value = {json.encode(Value.Num(1.5))}");
    var words = List<str>();
    ref words.push("a");
    print("Value = {json.encode(Value.Words(words))}");
    print("Value = {json.encode(Value.Named("n"))}");
    print("Value = {json.encode(Value.Missing)}");
    var scores = List<Maybe<int>>();
    ref scores.push(Maybe<int>.Just(3));
    ref scores.push(Maybe<int>.Nothing);
    let r = Report {
        role: Role.Admin, state: HostState.Online, best: Maybe<Shape>.Just(Shape.Id(1)), scores: scores,
        outcome: outcome(true), day: time.Weekday.Friday, price: Money { cents: 1250 }, blob: Opaque { x: 5 },
        anything: json.Value.Bool(true),
    };
    print("Report = {json.encode(r)}");
    let r2 = Report {
        role: Role.Member, state: HostState.Offline, best: Maybe<Shape>.Nothing, scores: List<Maybe<int>>(),
        outcome: outcome(false), day: time.Weekday.Monday, price: Money { cents: 5 }, blob: Opaque { x: 0 },
        anything: json.Value.Null,
    };
    print("Report = {json.encode(r2)}");
}
