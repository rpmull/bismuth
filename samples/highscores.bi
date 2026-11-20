// A high-score table in SQLite with std.db.sqlite: statements with ?
// parameters, rows read into a struct by column name, and a transaction
// that rolls back unless committed.
//
//   bic run highscores.bi

import std.db.sqlite;

struct Score {
    str name;
    int points;
    int? level;
}

fn record(sqlite.Db db, str name, int points, int level) : void ! sqlite.SqlError {
    let tx = db.begin()?;
    db.exec("insert into scores (name, points, level) values (?, ?, ?)", name, points, level)?;
    // keep the best ten; an error before commit() rolls the insert back
    db.exec("delete from scores where id not in (select id from scores order by points desc limit 10)")?;
    tx.commit()
}

fn main() : void ! sqlite.SqlError {
    let db = sqlite.open(":memory:")?;
    db.exec("create table scores (id integer primary key, name text not null, points int not null, level int)")?;

    record(db, "ryan", 1200, 3)?;
    record(db, "alex", 900, 2)?;
    record(db, "sam", 1500, 4)?;
    db.exec("insert into scores (name, points) values (?, ?)", "kim", 1100)?;

    for s in db.query<Score>("select name, points, level from scores where points > ? order by points desc", 1000)? {
        print("{s.name:<6} {s.points:>5}  level {s.level ?? 0}");
    }

    let best = db.rows("select count(*) as n, max(points) as top from scores")?;
    print("{best[0].int("n")?} scores, best {best[0].int("top")?}");
}
