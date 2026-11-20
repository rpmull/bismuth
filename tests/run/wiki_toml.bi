// The complete program of wiki/Data-Formats.md's TOML section: keep the two in
// step, so the page's code is known to run as printed.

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
