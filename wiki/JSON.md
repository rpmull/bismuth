# JSON

`std.encoding.json` reads and writes JSON (RFC 8259) two ways: as a
`Value` tree you walk by key and index, and straight to and from your own
structs with `json.encode` and `json.decode<T>`. The reference is in
[docs/stdlib.md](../docs/stdlib.md#json).

```bismuth
import std.encoding.json;
```

## Walking a document

`json.parse(text)` returns a `Value ! JsonError`. A `Value` is one of
`Null`, `Bool`, `Int`, `Float`, `Str`, `Array` or `Object`. Index it with a
key or a position, and ask for the type you expect: `int()`, `float()`,
`str()` and `bool()` each return a `T?`, null when the value is something
else.

```bismuth
let doc = json.parse(text)?;
let mesh = doc["nodes"][0]["mesh"].int() ?? -1;
```

A key or index that isn't there gives `Null`, so a chain like that never
fails half-way: the last call returns null and `??` picks the fallback.
Indexing returns a place inside the document, not a copy, so walking a big
file costs nothing. `for x in v` goes through an array's elements;
`v.members()` gives an object's members (`m.key`, `m.value`) in the order
they were written, and `v.items()` an array's elements, both as slices.
`len()`, `has(key)`, `keys()`, `kind()` and `isNull()`, `isInt()`,
`isNumber()`, `isStr()`, `isArray()`, `isObject()` and so on ask about a
value without converting it. `json.parseBytes(bytes)` parses a
`List<u8>`, such as a file from `fs.read`.

Numbers without a fraction or exponent that fit in an `int` are `Int`, the
rest `Float`; `float()` accepts both, and `int()` accepts a `Float` that is
a whole number.

## Errors

Parsing is strict: no trailing commas, comments, single quotes, leading
zeros or `NaN`, and strings must be valid UTF-8. An error says where:

```bismuth
match json.parse("\{\"a\": [1, 2,]\}") {
    Ok(v) => print("parsed"),
    Err(e) => print("error at {e.message()}"),   // error at 1:13: unexpected character ']'
}
```

`e.line()` and `e.col()` give the position as numbers. The variant tells a
syntax error (`JsonError.Syntax`) from JSON that doesn't fit the type you
decoded (`JsonError.Mismatch`).

## Structs

`json.encode(value)` writes any struct, `List`, `Map<str, V>`, tuple,
fixed array, vector, nullable or enum without data; `json.decode<T>(text)`
reads one back, straight from the text with no `Value` in between. Fields
are matched by name. A field that is missing from the JSON takes its
default value, a `T?` field without one is `null`, and members your struct
has no field for are skipped, so older and newer files keep loading.

```bismuth
struct Settings {
    str       player;
    int       volume = 80;
    bool      fullscreen = false;
    List<str> recent = List<str>();
    str?      lastLevel;
}
```

`json.encodePretty(value, indent = 2)` indents, and
`json.decodeBytes<T>(bytes)` reads from a `List<u8>`. A field of the wrong type, a number
that doesn't fit (`u8`, a ranged type like `int in 0..=100`), a missing
field without a default, or a repeated key is an error with its line and
column. `priv` fields are not written, and read back as their defaults.

## A complete program

```bismuth
import std.encoding.json;

struct Settings {
    str       player;
    int       volume = 80;
    bool      fullscreen = false;
    List<str> recent = List<str>();
    str?      lastLevel;
}

fn main() {
    // walking a document
    let scene = json.parse("\{\"asset\": \{\"version\": \"2.0\"\}, \"nodes\": [\{\"name\": \"root\", \"children\": [1, 2]\}, \{\"name\": \"wheel\", \"mesh\": 0, \"translation\": [1, 0, -0.5]\}, \{\"name\": \"light\"\}], \"meshes\": [\{\"name\": \"tire\"\}]\}").expect("scene");
    print("glTF {scene["asset"]["version"].str() ?? "?"}, {scene["nodes"].len()} nodes");
    for node in scene["nodes"] {
        let name = node["name"].str() ?? "unnamed";
        let mesh = node["mesh"].int();
        if mesh != null {
            print("{name}: mesh {scene["meshes"][mesh]["name"].str() ?? "?"} at x {node["translation"][0].float() ?? 0.0}");
        } else {
            print("{name}: {node["children"].len()} children");
        }
    }
    match json.parse("\{\"a\": [1, 2,]\}") {
        Ok(v) => print("parsed"),
        Err(e) => print("error at {e.message()}"),
    }

    // structs to JSON and back
    var s = Settings { player: "ryan", recent: ["forest", "caves"], lastLevel: "caves" };
    s.volume = 65;
    let text = json.encode(s);
    print(text);
    let back = json.decode<Settings>(text).expect("settings");
    print("{back.player} {back.volume} {back.recent.len} {back.lastLevel ?? "none"}");
    let old = json.decode<Settings>("\{\"player\": \"alex\"\}").expect("old");
    print("{old.player} {old.volume} {old.fullscreen} {old.recent.len} {old.lastLevel ?? "none"}");
    match json.decode<Settings>("\{\"player\": \"sam\", \"volume\": \"loud\"\}") {
        Ok(v) => print("?"),
        Err(e) => print("error at {e.message()}"),
    }
    print(json.encodePretty(old));
}
```

```
glTF 2.0, 3 nodes
root: 2 children
wheel: mesh tire at x 1.0
light: 0 children
error at 1:13: unexpected character ']'
{"player":"ryan","volume":65,"fullscreen":false,"recent":["forest","caves"],"lastLevel":"caves"}
ryan 65 2 caves
alex 80 false 0 none
error at 1:29: expected an integer, got a string
{
  "player": "alex",
  "volume": 80,
  "fullscreen": false,
  "recent": [],
  "lastLevel": null
}
```

## Building and writing

```bismuth
var o = json.object();
ref o.set("name", json.Value.Str("ryan"));
var tags = json.array();
ref tags.push(json.Value.Int(1));
ref o.set("tags", tags);
print(json.stringify(o));        // {"name":"ryan","tags":[1]}
print(json.pretty(o, indent: 4));
```

`set` replaces a member with the same key or adds one, `push` appends to
an array, and `remove(key)` takes a member out.

Floats are written in the shortest form that reads back as the same
number, so parsing and writing again gives the same values. NaN and the
infinities have no JSON form and are written as `null`.

For output too large to build first, `json.Writer.new()` (or
`Writer.pretty(indent)`) streams: `beginObject(n)` and `beginArray(n)`
(`n`, the count, is only a hint), `key`, `writeInt`, `writeStr`,
`writeFloat`, `writeBool`, `writeNull`, `value(v)` for a whole `Value`,
`endObject` and `endArray` place commas and indentation themselves, and
`take()` returns the text.

## How typed encoding works

There is no reflection at run time. `json.encode` calls `core.serialize`,
for which the compiler generates a function per type that calls the
`Writer`'s methods field by field, as it generates formatting and the
network wire format. Decoding works the same way with the `Reader`, which
parses as it goes; a struct field's name is compared with the key where it
lies in the text, so decoding allocates only the values it keeps.

## Attributes, enums with data and dynamic fields

`@serde(...)` attributes shape the JSON as serde's do in Rust, for APIs
whose names and layout you don't choose:

```bismuth
@serde(renameAll: "snake_case")
struct Container {
    str containerId;                       // "container_id"
    @serde(rename: "Names") List<str> names;
    @serde(skipIfNull) str? status = null;
    @serde(default) int restarts;          // 0 when missing
    @serde(flatten) Map<str, json.Value> rest;   // every other member
}

@serde(tag: "type")
enum Event {
    Started(str id, int pid),              // {"type": "Started", "id": ..., "pid": ...}
    Stopped(StopInfo),
}
```

Enums with data are externally tagged (`{"Started": {...}}`) unless the
enum says `tag:` (internally tagged), `tag:` and `content:` (adjacently
tagged) or `untagged`. A `json.Value` field holds any JSON, and a
`json.RawValue` field keeps a member's text untouched. The whole list is
in [docs/stdlib.md](../docs/stdlib.md#json).

For input that arrives in pieces, `json.Pull` hands out tokens as soon
as they are complete, without building the document.

Not supported: `Shared<T>` fields and maps with non-`str` keys (each is a
compile error), and `net`'s `codec: .json`.
