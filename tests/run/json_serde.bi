// std.encoding.json with @serde attributes: renamed fields (one by one
// and renameAll), aliases, skipped fields, skipIfNull and skipIfEmpty,
// defaults, flattened structs and maps, denyUnknownFields; enums with
// data, externally, internally and adjacently tagged and untagged, with
// renamed variants and an @serde(other) fallback; and json.Value and
// json.RawValue as struct fields.
import std.encoding.json;

@serde(renameAll: "snake_case")
struct Container {
    str containerId;
    @serde(rename: "Names") List<str> names;
    @serde(alias: "img") str image;
    @serde(skip) int cached = 42;
    @serde(skipIfNull) str? status = null;
    @serde(skipIfEmpty) List<str> labels = List<str>();
    @serde(skipIfEmpty) str note = "";
    @serde(default) int restartCount;
    @serde(default) str command;
    @serde(default) List<int> ports;
    @serde(flatten) Meta meta;
    @serde(flatten) Map<str, json.Value> extra;
}

@serde(renameAll: "camelCase")
struct Meta {
    str createdBy;
    int schemaVersion = 1;
}

@serde(denyUnknownFields)
struct Strict {
    int a;
    int b = 2;
}

@serde(default)
struct Loose {
    str name;
    int count;
    bool on;
    Inner inner;
}

struct Inner {
    str label;
    int level = 3;
}

// externally tagged (the default for enums with data)
enum Shape {
    Circle(f64 r),
    Rect(f64 w, f64 h),
    Point,
    Tagged(str),
    Pair(int, int),
}

// internally tagged, as {"type": "...", ...}
@serde(tag: "type", renameAll: "snake_case")
enum Event {
    Started(str id, int pid),
    Stopped(StopInfo),
    @serde(rename: "oom", alias: "out_of_memory") OutOfMemory,
    Labels(Map<str, str>),
    @serde(other) Unknown,
}

struct StopInfo {
    str id;
    int code = 0;
}

// adjacently tagged
@serde(tag: "t", content: "c")
enum Msg {
    Ping,
    Text(str),
    Move(int x, int y),
}

// untagged: the first variant that fits
@serde(untagged)
enum Port {
    Number(int),
    Range(PortRange),
    Spec(str),
    Nothing,
}

struct PortRange {
    int from;
    int to;
}

@serde(renameAll: "SCREAMING_SNAKE_CASE")
enum Level { Debug, InfoLevel, Warn }

@serde(renameAll: "kebab-case")
struct Kebab {
    int maxRetries;
    bool useHTTPProxy;
    Level level;
}

// @serde on a variant's own values, internally tagged and externally
@serde(tag: "kind")
enum Note {
    Text(@serde(rename: "body", alias: "text") str text, @serde(skipIfNull) str? author, @serde(skipIfEmpty, default) List<str> tags),
    Mark(@serde(default) int at, @serde(skip) int cache),
}

enum Ext {
    Item(@serde(skipIfNull) int? n, @serde(rename: "label") str name),
    Pair(int, int),
}

struct WithValue {
    str name;
    json.Value config;
    json.RawValue raw;
    List<json.Value> list;
}

fn show<T>(view str what, view str text) {
    match json.decode<T>(text) {
        Ok(v) => print("{what}: {json.encode(v)}"),
        Err(e) => print("{what}: error {e.message()}"),
    }
}

fn main() {
    var c = Container {
        containerId: "abc", names: ["/web"], image: "nginx", restartCount: 0, command: "",
        ports: [80, 443], meta: Meta { createdBy: "ryan" }, extra: Map<str, json.Value>(),
    };
    print(json.encode(c));
    c.status = "running";
    ref c.labels.push("a=b");
    c.note = "n";
    ref c.extra.set("x_custom", json.Value.Int(7));
    print(json.encode(c));
    let text = "\{\"container_id\": \"d\", \"Names\": [], \"img\": \"alpine\", \"createdBy\": \"me\", \"schemaVersion\": 3, \"other\": [1, \{\"k\": null\}], \"zz\": \"q\"\}";
    let back = json.decode<Container>(text).expect("container");
    print("{back.containerId} {back.image} cached {back.cached} status {back.status ?? "-"} restarts {back.restartCount} cmd [{back.command}] ports {back.ports} meta {back.meta.createdBy} {back.meta.schemaVersion} extra {back.extra.len()} {json.stringify(back.extra.get("other") ?? json.Value.Null)}");
    print(json.encode(back));
    show<Container>("missing meta", "\{\"container_id\": \"d\", \"Names\": [], \"image\": \"x\"\}");
    show<Container>("duplicate", "\{\"container_id\": \"d\", \"Names\": [], \"image\": \"x\", \"img\": \"y\", \"createdBy\": \"z\"\}");

    show<Strict>("strict ok", "\{\"a\": 1\}");
    show<Strict>("strict unknown", "\{\"a\": 1, \"c\": 3\}");
    show<Loose>("loose empty", "\{\}");
    show<Loose>("loose some", "\{\"name\": \"n\", \"inner\": \{\"label\": \"l\"\}\}");

    // externally tagged
    let List<Shape> shapes = [Shape.Circle(1.5), Shape.Rect(2, 3), Shape.Point, Shape.Tagged("t"), Shape.Pair(1, 2)];
    let st = json.encode(shapes);
    print(st);
    print(json.encode(json.decode<List<Shape>>(st).expect("shapes")));
    show<Shape>("shape bad", "\"Circle\"");
    show<Shape>("shape unknown", "\{\"Hexagon\": 1\}");
    show<Shape>("shape two keys", "\{\"Point\": null, \"Circle\": \{\"r\": 1\}\}");
    show<Shape>("shape missing", "\{\"Rect\": \{\"w\": 1\}\}");

    // internally tagged
    var labels = Map<str, str>();
    ref labels.set("app", "web");
    let List<Event> events = [Event.Started("c1", 99), Event.Stopped(StopInfo { id: "c1", code: 137 }), Event.OutOfMemory, Event.Labels(labels), Event.Unknown];
    let et = json.encode(events);
    print(et);
    print(json.encode(json.decode<List<Event>>(et).expect("events")));
    show<Event>("tag later", "\{\"pid\": 5, \"id\": \"x\", \"type\": \"started\"\}");
    show<Event>("alias", "\{\"type\": \"out_of_memory\"\}");
    show<Event>("other", "\{\"type\": \"paused\", \"since\": 3\}");
    show<Event>("no tag", "\{\"id\": \"x\"\}");
    show<Event>("not object", "[1]");
    show<Event>("stopped default", "\{\"type\": \"stopped\", \"id\": \"q\"\}");

    // adjacently tagged
    let List<Msg> msgs = [Msg.Ping, Msg.Text("hi"), Msg.Move(1, -2)];
    let mt = json.encode(msgs);
    print(mt);
    print(json.encode(json.decode<List<Msg>>(mt).expect("msgs")));
    show<Msg>("content first", "\{\"c\": \"yo\", \"t\": \"Text\"\}");
    show<Msg>("no content", "\{\"t\": \"Move\"\}");

    // untagged
    show<List<Port>>("ports", "[8080, \{\"from\": 1, \"to\": 9\}, \"80/tcp\", null]");
    show<Port>("port none", "true");
    let List<Port> ps = [Port.Number(1), Port.Range(PortRange { from: 2, to: 3 }), Port.Spec("s"), Port.Nothing];
    print(json.encode(ps));

    // renameAll on enums without data and kebab-case fields
    let k = Kebab { maxRetries: 3, useHTTPProxy: true, level: Level.InfoLevel };
    let kt = json.encode(k);
    print(kt);
    print(json.encode(json.decode<Kebab>(kt).expect("kebab")));

    // json.Value and RawValue fields
    let wt = "\{\"name\": \"w\", \"config\": \{\"a\": [1, 2.5, \"x\", true, null], \"b\": \{\}\}, \"raw\": \{ \"keep\" : [1,  2] \}, \"list\": [1, \"two\"]\}";
    let wv = json.decode<WithValue>(wt).expect("withvalue");
    print("config {json.stringify(wv.config)} raw [{wv.raw.text}] list {wv.list.len}");
    print(json.encode(wv));
    print("raw value {json.stringify(wv.raw.value().expect("raw"))}");
    show<json.Value>("value", " [1, -2, 3.25, \"s\", \{\"k\": [null]\}] ");

    // a variant's values honour their @serde attributes
    let List<Note> notes = [Note.Text("hi", null, []), Note.Text("yo", "ann", ["a"]), Note.Mark(4, 99)];
    let nt = json.encode(notes);
    print(nt);
    print(json.encode(json.decode<List<Note>>(nt).expect("notes")));
    show<Note>("note alias", "\{\"kind\": \"Text\", \"text\": \"t\"\}");
    show<Note>("note default", "\{\"kind\": \"Mark\", \"cache\": 5\}");
    show<Note>("note missing", "\{\"kind\": \"Text\", \"author\": \"x\"\}");
    let List<Ext> exts = [Ext.Item(null, "a"), Ext.Item(7, "b"), Ext.Pair(1, 2)];
    let xt = json.encode(exts);
    print(xt);
    print(json.encode(json.decode<List<Ext>>(xt).expect("exts")));

    // floats in the shortest form, exponents as serde_json writes them
    let List<f64> fs = [1e-7, -2.5e-8, 1e16, 1.5e16, 1e15, 0.00001, 0.000001, 1.0, -0.0, 0.1, 1.7976931348623157e308, 5e-324];
    print(json.encode(fs));
    print(json.stringify(json.parse("[1e-7, 2.5E+16, 1E-400, 123456789e-20]").expect("floats")));
}
