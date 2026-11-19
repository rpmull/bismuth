// Lazy queries with the linq module: where, orderBy/thenBy, groupBy,
// join and friends, and collecting into the collections module's types.
//
//   bic run queries.bi

import std.linq;

struct Player {
    str name;
    str team;
    int score;
}

fn main() {
    let List<Player> players = [
        Player { name: "ryan", team: "red", score: 42 },
        Player { name: "alex", team: "blue", score: 37 },
        Player { name: "sam", team: "red", score: 37 },
        Player { name: "kim", team: "blue", score: 55 },
        Player { name: "lee", team: "green", score: 12 },
    ];

    // nothing runs until toList pulls the elements through
    let top = players.query()
        .where(p => p.score > 20)
        .orderByDescending(p => p.score)
        .thenBy(p => p.name)
        .select(p => "{p.name} ({p.score})")
        .take(3)
        .toList();
    print("top 3: {top}");

    for g in players.query().groupBy(p => p.team) {
        let total = g.items.query().sum(p => p.score);
        print("team {g.key}: {total} points from {g.len()}");
    }

    let List<(str, str)> captains = [("red", "ryan"), ("blue", "kim")];
    let follows = players.query()
        .join(captains.query(), p => p.team, c => c.0, (p, c) => (p.name, c.1))
        .where(t => t.0 != t.1)
        .select(t => "{t.0} follows {t.1}")
        .toList();
    print("{follows}");

    let avg = players.query().average(p => p.score) ?? 0.0;
    let best = players.query().maxBy(p => p.score);
    print("average {avg:.1}, best {best?.name ?? "-"}, any below 10: {players.query().any(p => p.score < 10)}");

    // a SortedSet (from the collections module) answers range questions
    let scores = players.query().select(p => p.score).toSortedSet();
    print("scores {scores}, just below 40: {scores.lower(40) ?? -1}, from 40: {scores.ceiling(40) ?? -1}");

    let byTeam = players.query().toLookup(p => p.team);
    print("red team: {byTeam.get("red").query().select(p => p.name).joinStr(", ")}");

    let squares = linq.range(1, 10).select(x => x * x);
    print("even squares {squares.where(x => x % 2 == 0).toList()}, running total {squares.take(4).scan(0, (a, x) => a + x).toList()}");
}
