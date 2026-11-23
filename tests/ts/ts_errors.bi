// bic ts: types without a JSON form, misused @ts options and two types
// with one TypeScript name are errors (no .d.ts: the runner expects
// these errors from bic ts).
import tsmods.geo;
import std.time;

@ts
struct Raw {
    *u8 data; // error: *u8 cannot be serialized: it is a raw pointer, so it has no TypeScript type
    Map<int, str> byId; // error: Map<i64, str> cannot be serialized: map keys must be str
    Shared<str> shared; // error: Shared<str> cannot be serialized: it is a std handle with private state, not plain data, so it has no TypeScript type
    time.Zone zone; // error: Zone cannot be serialized: it is a std handle with private state, not plain data, so it has no TypeScript type
    fn(int) : int callback; // error: fn(i64) : i64 cannot be serialized, so it has no TypeScript type
    @serde(skipIfNull) int count; // error: @serde(skipIfNull) needs a nullable field, not i64
    @ts(optional, bogus) int x; // error: @ts(bogus) is not an option for a field (it takes optional, as: "...")
}

@ts(optional) // error: @ts(optional) is not an option for a struct (it takes name: "...", as: "...")
struct Opt { int a; }

@ts(name: "not a name") // error: @ts(name: "not a name") is not a TypeScript identifier
struct BadName { int a; }

@ts
@serde(tag: "kind")
enum Tagged {
    Pair(int, int), // error: variant Pair of an enum with @serde(tag: ...) can't hold several unnamed values
    @ts(optional) Plain, // error: @ts(optional) is not an option for a variant (it takes skip)
    Valued(@ts(skip) int a), // error: @ts(skip) is not an option for a variant's value (it takes optional, as: "...")
    Flat(@serde(flatten) Opt o), // error: @serde(flatten) is not an option for a variant's value
    Count(@serde(skipIfEmpty) int n), // error: @serde(skipIfEmpty) needs a str, List, Map or nullable field, not i64
}

@ts
enum Loose {
    Two(@serde(rename: "a") int, int), // error: @serde(rename:) is not an option for an unnamed value (it takes no options)
}

@ts
struct Point { int x; } // error: are both Point in TypeScript: rename one with @ts(name: "...")

@ts
struct UsesGeo { geo.Point p; }

fn main() {}
