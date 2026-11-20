// The complete program of wiki/Databases.md: keep the two in step, so
// the page's code is known to run as printed.

import std.db.sqlite;

struct Score {
    str name;
    int points;
    str? clan;          // NULL in the database is null here
}

fn addScore(sqlite.Db db, str name, int points) : void ! sqlite.SqlError {
    let tx = db.begin()?;
    db.exec("insert into scores (name, points) values (?, ?)", name, points)?;
    if points > 10000 {
        // returning drops tx without commit(), which rolls the insert back
        return sqlite.SqlError { code: sqlite.CONSTRAINT, message: "{points} is not believable" };
    }
    tx.commit()
}

fn main() : void ! sqlite.SqlError {
    let db = sqlite.open(":memory:")?;      // or a file: sqlite.open("game.db")
    db.exec("create table scores (name text not null, points int not null, clan text)")?;

    db.exec("insert into scores values (?, ?, ?)", "ryan", 1200, "red")?;
    addScore(db, "alex", 900)?;
    match addScore(db, "cheater", 99999) {
        Ok(v) => {},
        Err(e) => print("refused: {e.message}"),
    }

    for s in db.query<Score>("select name, points, clan from scores where points > ? order by points desc", 500)? {
        print("{s.name}: {s.points} ({s.clan ?? "no clan"})");
    }

    let rows = db.rows("select count(*) as n, sum(points) as total from scores")?;
    print("{rows[0].int("n")?} scores, {rows[0].int("total")?} points");

    match db.exec("insert into scores (name) values (?)", "nobody") {
        Ok(n) => {},
        Err(e) => print("error {e.code}: {e.message}"),
    }
}
