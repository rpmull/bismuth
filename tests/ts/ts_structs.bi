// bic ts: structs and type aliases. Each struct is an interface of the
// members std.encoding.json writes: renamed (one by one and renameAll),
// skipped, private and flattened fields, T? as T | null (optional when
// skipIfNull or skipIfEmpty leaves it out, or @ts(optional)), lists,
// maps, tuples, fixed arrays and chars; plain, ranged and distinct type
// aliases by name when marked @ts and in place otherwise; // comments as
// JSDoc. main prints values as the server would send them, for
// tests/runner.bi to check against the declarations with tsc.
import std.encoding.json;

// Hit points.
@ts
type Hp = int in 0..=100;

// A share of something, below 1.
@ts
type Ratio = f64 in 0.0..1.0;

@ts
type HostId = str;

@ts
distinct type Port = u16;

// not marked: written out in place
type Tags = List<str>;
type Percent = int in 0..=100;

// A host on the mesh.
//
// Hosts join with an */ invite.
@ts
@serde(renameAll: "camelCase")
struct Host {
    // The host's id, from its key.
    HostId hostId;
    str display_name;
    str? address;
    @serde(skipIfNull) str? os;
    @serde(skipIfEmpty) Tags labels;
    @serde(skipIfEmpty) str note;
    @serde(rename: "cpu-load") Ratio load;
    Hp health;
    Percent disk;
    Port port;
    List<Port> extraPorts;
    Map<str, f64> temps;
    (str, int) lastSeen;
    [3]f32 position;
    char grade;
    bool online;
    u64 bytesIn;
    i8 rssi;
    @serde(skip) int cacheHits;
    priv int secret = 0;
    @ts(optional) str? owner;
    @ts(as: "`$\{number}.$\{number}`") str version;
    List<List<int>?> history;
    json.Value raw;
}

// Labels shared by several resources.
struct Meta {
    str createdBy;
    int revision;
}

@ts
@serde(renameAll: "snake_case")
struct Service {
    str serviceName;
    // Its labels and the like, inline.
    @serde(flatten) Meta meta;
    // Anything else the service reports.
    @serde(flatten) Map<str, json.Value> extra;
}

@ts
struct Settings {
    @serde(flatten) Map<str, str> values;
}

@ts
struct Empty {}

fn main() {
    var temps = Map<str, f64>();
    ref temps.set("cpu", 61.5);
    var hist = List<List<int>?>();
    ref hist.push(null);
    var h1 = List<int>();
    ref h1.push(3);
    ref hist.push(h1);
    let host = Host {
        hostId: "h-1", display_name: "alpha", address: null, os: "linux", labels: List<str>(), note: "",
        load: 0.25, health: 100, disk: 40, port: Port(8080), extraPorts: List<Port>(), temps: temps,
        lastSeen: ("boot", 12), position: [1.0, 2.5, 0.0], grade: 'A', online: true, bytesIn: 18446744073709551615,
        rssi: -60, cacheHits: 3, owner: null, version: "1.2", history: hist, raw: json.Value.Str("x"),
    };
    print("Host = {json.encode(host)}");
    var labels = List<str>();
    ref labels.push("db");
    let host2 = Host {
        hostId: "h-2", display_name: "beta", address: "10.0.0.2", os: null, labels: labels, note: "spare",
        load: 0.0, health: 0, disk: 0, port: Port(1), extraPorts: List<Port>(), temps: Map<str, f64>(),
        lastSeen: ("", 0), position: [0.0, 0.0, 0.0], grade: 'b', online: false, bytesIn: 0,
        rssi: 0, cacheHits: 0, owner: "ryan", version: "0.1", history: List<List<int>?>(), raw: json.Value.Null,
    };
    print("Host = {json.encode(host2)}");
    var extra = Map<str, json.Value>();
    ref extra.set("replicas", json.Value.Int(3));
    let svc = Service { serviceName: "web", meta: Meta { createdBy: "ryan", revision: 2 }, extra: extra };
    print("Service = {json.encode(svc)}");
    var vals = Map<str, str>();
    ref vals.set("theme", "dark");
    print("Settings = {json.encode(Settings { values: vals })}");
    print("Empty = {json.encode(Empty {})}");
}
