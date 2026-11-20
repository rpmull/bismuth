// Data formats: a TOML config decides how to rank the rows of a CSV file,
// and the result is written back out as CSV.
import std.encoding.csv;
import std.encoding.toml;

const CONFIG = "
[leaderboard]
title = \"Weekly ladder\"
rank_by = \"score\"
top = 3
min_games = 2
";

const SCORES = "player,games,score
ada,5,1840
\"lin, jr.\",3,2210
grace,1,2990
alan,4,1990
barbara,2,1720
";

struct Entry {
    str name;
    int score;
}

fn main() {
    let cfg = toml.parse(CONFIG).expect("config");
    let board = cfg.getTable("leaderboard") ?? toml.Table.new();
    let rankBy = board.getStr("rank_by") ?? "score";
    let top = board.getInt("top") ?? 10;
    let minGames = board.getInt("min_games") ?? 0;

    var r = csv.parse(SCORES, { header: true });
    let names = ref r.header();
    if names.isErr() { panic("no header"); }
    let nameCol = r.column("player") ?? 0;
    let gamesCol = r.column("games") ?? 1;
    let rankCol = r.column(rankBy) ?? 2;
    var entries = List<Entry>();
    for row in r {
        // fields are views into the text: only the names kept are copied
        if row[gamesCol].parseInt().or(0) < minGames { continue; }
        ref entries.push(Entry { name: row[nameCol].str(), score: row[rankCol].parseInt().or(0) });
    }
    let ranked = entries.sortBy((a, b) => a.score > b.score);

    print("{board.getStr("title") ?? "Ladder"}, by {rankBy}, at least {minGames} games:");
    var w = csv.writer();
    ref w.writeRow(["rank", "player", rankBy]);
    var i = 0;
    while i < ranked.len && i < top {
        print("  {i + 1}. {ranked[i].name:<10} {ranked[i].score}");
        ref w.value(i + 1);
        ref w.field(ranked[i].name);
        ref w.value(ranked[i].score);
        ref w.endRow();
        i += 1;
    }
    printRaw(w.str());
}
