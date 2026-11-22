# Data formats: CSV, TOML and YAML

Three text formats come with the standard library besides JSON:
`std.encoding.csv` for tables of comma-separated values,
`std.encoding.toml` for TOML 1.0 configuration files, and
`std.encoding.yaml` for YAML 1.2 (see the last section). All three are written in Bismuth, read from a `str` (CSV
also from a file), report errors as `line:col: why`, and write as well as
read. The reference is in [docs/stdlib.md](../docs/stdlib.md#csv).

## CSV

```bismuth
import std.encoding.csv;
```

`csv.parse(text, options)` returns a `Reader`. Iterate it with `for`, or
call `ref r.read()`, which returns the next `Row`, or null at the end.
`row[i]` is a `Field`; with `header: true`, `r.column("units")` gives a
column's index and `row.field("units")` looks a field up by name.

Fields are **views**: a `Field` points into the text being read, so
reading a file of a million rows allocates nothing per field. Turn a field
into what you need: `parseInt()` and `parseFloat()` read numbers straight
from the buffer, `eq("x")` compares without copying, and `str()` copies it
when you keep it. A row is valid until the next read.

The reader follows RFC 4180: a field in quotes may hold the delimiter,
line breaks and doubled quotes (`"say ""hi"""` is `say "hi"`), and rows
end in `\n` or `\r\n`. Blank lines are skipped and a UTF-8 byte order
mark is dropped. Options:

| Option | Default | Meaning |
|---|---|---|
| `delimiter` | `','` | any ASCII character: `'\t'`, `';'` |
| `quote` | `'"'` | the quoting character |
| `header` | `false` | the first record names the columns |
| `mode` | `.strict` | `.strict` rejects stray quotes, unclosed quotes and rows of the wrong length; `.lenient` reads them as well as it can |
| `crlf` | `false` | the writer ends rows with `\r\n` |

A `for` loop can't return an error, so it stops at the first one and keeps
it: check `r.err()` after the loop, as the program below does. With
`read()` the error comes back as a result. `csv.fromFile(f, options)`
reads an open file in chunks, so a file larger than memory streams
through; `csv.readAll(text)` reads everything into lists of strings when
that's simpler. Errors are `CsvError.Syntax(line, col, why)`, or an
`fs.IoError` from the file; `message()` gives `line:col: why`.

`csv.writer(options)` builds CSV text: `field(s)` for a string, `value(v)`
for any value, `endRow()`, or `writeRow([...])` for a whole row. Fields are
quoted only when they need it. `str()` copies the text, `take()` hands it
over, and `flush(ref file)` writes it out and empties the writer, so a
large file can be written as it grows.

This program totals sales per region and writes the totals as CSV:

```bismuth
import std.encoding.csv;

const SALES = "region,item,units,price
north,widget,12,2.50
south,widget,3,2.50
north,\"gadget, large\",1,19.99
east,widget,7,2.50
south,\"gadget, large\",2,19.99
";

fn main() : void ! csv.CsvError {
    var totals = Map<str, f64>();
    var regions = List<str>();
    var r = csv.parse(SALES, { header: true });
    ref r.header()?;
    let regionCol = r.column("region") ?? 0;
    let unitsCol = r.column("units") ?? 2;
    let priceCol = r.column("price") ?? 3;
    for row in r {
        let region = row[regionCol].str();
        let units = row[unitsCol].parseInt().or(0);
        let price = row[priceCol].parseFloat().or(0.0);
        if !totals.has(region) { ref regions.push(region); }
        ref totals.set(region, (totals.get(region) ?? 0.0) + f64(units) * price);
    }
    let e = r.err();
    if e != null { return e; }

    var w = csv.writer();
    ref w.writeRow(["region", "revenue"]);
    for region in regions {
        ref w.field(region);
        ref w.field("{totals.get(region) ?? 0.0:.2}");
        ref w.endRow();
    }
    printRaw(w.str());

    match csv.readAll("a,b\n1,\"2\n") {
        Ok(rows) => print("{rows}"),
        Err(err) => print("error: {err.message()}"),
    }
}
```

```
region,revenue
north,49.99
south,47.48
east,17.50
error: 2:3: quoted field is not closed
```

## TOML

```bismuth
import std.encoding.toml;
```

`toml.parse(text)` returns the document's root `Table`. Look values up by
key (`get`, or typed `getStr`, `getInt`, `getFloat`, `getBool`,
`getDateTime`, `getArray`, `getTable`, each null when the key is missing
or holds another type; `getFloat` also takes an integer) or by dotted
path with `at("server.port")`. `set(key, value)`, `has`, `keys` and `len`
work as on a `Map`, and an `Array` has `len`, `get(i)`, `a[i]` and
`push`. A
`Value` is an enum (`String`, `Integer`, `Float`, `Boolean`, `DateTime`,
`Array`, `Table`) with `asStr()`, `asInt()` and so on, `typeName()`, and
`str()` for its TOML text. `for k, v in table` walks a table in the
document's order.

Dates and times keep which of TOML's four kinds they are (offset
date-time, local date-time, local date, local time) and hold a
`std.time` `Date` and `Time`, so `d.date.weekday()` works on them
directly; `d.local()` is a `time.DateTime`, and `d.instant()` a
`time.Timestamp?` (null unless the value has an offset).

Tables and arrays are **handles**: a copy shares the table, the way a
`Shared` does. Looking things up never copies a subtree, and a table
taken out of a document can be changed in place, as the program below
changes `[map]`. `deepCopy()` makes an independent copy.

`toml.encode(table)` writes a document back: plain keys first, then
`[tables]` and `[[arrays of tables]]`. Comments and the formatting of the
original are not kept.

The parser rejects everything TOML 1.0 forbids, such as a key defined
twice, a repeated `[table]` header or a value with the wrong syntax, and
says where. It passes all the TOML 1.0 cases of the
[toml-test](https://github.com/toml-lang/toml-test) suite.

```bismuth
import std.encoding.toml;

const CONFIG = "
title = \"arena\"
max_players = 16
tick_rate = 60.0
started = 2026-11-20T18:00:00Z

[map]
name = \"canyon\"
size = [256, 128]

[[bots]]
name = \"scout\"
skill = 3

[[bots]]
name = \"tank\"
skill = 5
";

fn main() : void ! toml.TomlError {
    let cfg = toml.parse(CONFIG)?;
    let title = cfg.getStr("title") ?? "untitled";
    let players = cfg.getInt("max_players") ?? 8;
    let tick = cfg.getFloat("tick_rate") ?? 30.0;
    print("{title}: {players} players at {tick} Hz, map {cfg.at("map.name")?.asStr() ?? "?"}");

    let size = cfg.at("map.size")?.asArray() ?? toml.Array.new();
    print("map is {size[0].asInt() ?? 0} by {size[1].asInt() ?? 0}");

    let started = cfg.getDateTime("started");
    if started != null { print("started on a {started.date.weekday()}, {started.date} at {started.time.hour}:{started.time.minute:02} UTC"); }

    for bot in cfg.getArray("bots") ?? toml.Array.new() {
        let b = bot.asTable() ?? toml.Table.new();
        print("bot {b.getStr("name") ?? "?"} skill {b.getInt("skill") ?? 0}");
    }

    // change it and write it back out
    var map = cfg.getTable("map") ?? toml.Table.new();
    ref map.set("name", toml.Value.String("mesa"));
    ref map.set("night", toml.Value.Boolean(true));
    printRaw(toml.encode(cfg));

    match toml.parse("a = 1\nb = [1, 2\nc = 3\n") {
        Ok(doc) => print("parsed"),
        Err(e) => print("error: {e.message()}"),
    }
}
```

```
arena: 16 players at 60.0 Hz, map canyon
map is 256 by 128
started on a Friday, 2026-11-20 at 18:00 UTC
bot scout skill 3
bot tank skill 5
title = "arena"
max_players = 16
tick_rate = 60.0
started = 2026-11-20T18:00:00Z

[map]
name = "mesa"
size = [256, 128]
night = true

[[bots]]
name = "scout"
skill = 3

[[bots]]
name = "tank"
skill = 5
error: 3:1: expected , or ] in an array
```

## YAML

`std.encoding.yaml` reads every YAML 1.2 document (it passes the whole
yaml-test-suite) into a `yaml.Value`, or straight into structs as JSON
does, with the same `@serde` attributes:

```bismuth
import std.encoding.yaml;

struct Service {
    str? image = null;
    @serde(default) List<str> ports;
}

struct Compose {
    Map<str, Service> services;
}

fn main() : void ! yaml.YamlError {
    let c = yaml.decode<Compose>("services:\n  web:\n    image: nginx\n    ports: [\"80:80\"]\n")?;
    print(c.services.get("web")?.image ?? "-");   // nginx
    print(yaml.encode(c));
}
```

Anchors, aliases and merge keys (`<<: *defaults`) work, aliases can't
blow up into billions of nodes, and errors say `line:col: why`. A
`yaml.Parser` gives the events one by one, as libyaml does, and
`yaml.Emitter` writes them back. Details are in
[docs/stdlib.md](../docs/stdlib.md#yaml).

## Not yet

- Reading CSV rows or TOML tables straight into your structs by field
  name, as [`json.decode<T>`](JSON.md#structs) and `std.db.sqlite`'s
  `query<T>` do.
- CSV over network streams (`net` reads are async).
- Keeping comments and layout when a TOML file is edited and written back.
