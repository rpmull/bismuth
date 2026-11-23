// std.db.sqlite: statements with parameters, rows into structs and untyped
// rows, blobs and NULLs, errors with their codes, the statement cache.
import std.db.sqlite;

struct Score {
    str name;
    int points;
}

struct Player {
    int id;
    str name;
    f64 rating;
    bool active;
    List<u8> avatar;
    str? clan;
    i32? level;
}

struct Small {
    u8 qty;
}

struct Named {
    str name;
}

fn show(view sqlite.SqlError e) { print("  error {e.code} (primary {e.primary()}): {e.message}"); }

fn players(sqlite.Db db) : void ! sqlite.SqlError {
    db.exec("create table players (id integer primary key, name text unique not null, rating real, active int, avatar blob, clan text, level int)")?;
    let List<u8> pic = [1, 2, 254, 255];
    let str? noClan = null;
    let i32? lvl = 7;
    db.exec("insert into players (name, rating, active, avatar, clan, level) values (?, ?, ?, ?, ?, ?)", "ryan", 4.25, true, pic, "red", lvl)?;
    print("inserted id {db.lastInsertId()}");
    let List<u8> none = [];
    let i32? noLevel = null;
    db.exec("insert into players (name, rating, active, avatar, clan, level) values (?, ?, ?, ?, ?, ?)", "alex", 3.5, false, none, noClan, noLevel)?;
    print("inserted id {db.lastInsertId()}, changed {db.changes()}");
    for p in db.query<Player>("select * from players order by id")? {
        print("  {p.id} {p.name} {p.rating:.2} active={p.active} avatar={p.avatar} clan={p.clan ?? "-"} level={p.level ?? -1}");
    }
    // columns map by name, in any order; extra columns are ignored
    let names = db.query<Named>("select id, upper(name) as NAME from players where rating > ?", 4.0)?;
    print("by name: {names.len} {names[0].name}");
}

fn untyped(sqlite.Db db) : void ! sqlite.SqlError {
    let rows = db.rows("select id, name, rating, avatar, clan from players order by id")?;
    print("columns {rows[0].columns()}");
    for r in rows {
        print("  {r}");
        let clan = r.strOrNull("clan")?;
        print("  id {r.int(0)?} name {r.str("name")?} rating {r.f64(2)?:.2} avatar {(r.blob("avatar")?).len} clan {clan ?? "none"}");
    }
    let one = db.rows("select count(*) as n, sum(rating) as total from players")?;
    print("count {one[0].int("n")?} total {one[0].f64("total")?:.2}");
    let v = one[0].value(0)?;
    print("value {v.sql()} is {v.typeName()}");
    match rows[1].str("clan") {
        Ok(s) => print("??"),
        Err(e) => show(e),
    }
    match rows[0].int("rating") {
        Ok(s) => print("??"),
        Err(e) => show(e),
    }
    match rows[0].int("nope") {
        Ok(s) => print("??"),
        Err(e) => show(e),
    }
    match rows[0].int(9) {
        Ok(s) => print("??"),
        Err(e) => show(e),
    }
}

fn errors(sqlite.Db db) {
    print("errors:");
    match db.exec("select * from missing") {
        Ok(n) => print("??"),
        Err(e) => show(e),
    }
    match db.exec("insert into players (name) values (?)", "ryan") {
        Ok(n) => print("??"),
        Err(e) => show(e),
    }
    print("  unique? {(db.exec("insert into players (name) values (?)", "ryan").err()?.code ?? 0) == sqlite.CONSTRAINT_UNIQUE}");
    match db.exec("insert into players (name, rating) values (?, ?)", "solo") {
        Ok(n) => print("??"),
        Err(e) => show(e),
    }
    match db.query<Score>("select name from players") {
        Ok(l) => print("??"),
        Err(e) => show(e),
    }
    match db.query<Score>("select name, rating as points from players") {
        Ok(l) => print("??"),
        Err(e) => show(e),
    }
    match db.query<Score>("select name, level as points from players order by id") {
        Ok(l) => print("??"),
        Err(e) => show(e),
    }
    match db.query<Small>("select 300 as qty") {
        Ok(l) => print("??"),
        Err(e) => show(e),
    }
    match db.query<int>("select 1") {
        Ok(l) => print("??"),
        Err(e) => show(e),
    }
    match db.exec("this is not sql") {
        Ok(n) => print("??"),
        Err(e) => show(e),
    }
}

fn scripts(sqlite.Db db) : void ! sqlite.SqlError {
    // several statements in one exec, without parameters
    db.exec("create table scores (name text, points int); insert into scores values ('a', 10); insert into scores values ('b', 20);")?;
    var total = 0;
    for i in 0..50 {
        // the same SQL text reuses one prepared statement
        total += db.exec("insert into scores values (?, ?)", "p{i}", i * 100)?;
    }
    print("inserted {total}");
    let top = db.query<Score>("select name, points from scores where points > ? order by points desc limit ?", 4500, 3)?;
    for s in top { print("  {s.name} {s.points}"); }
    let low = db.query<Score>("select name, points from scores where points < ? order by points", 100)?;
    print("low {low.len}: {low.map(s => s.name).join(", ")}");
}

fn cache() : void ! sqlite.SqlError {
    // a tiny cache: statements are evicted and prepared again
    let db = sqlite.open(":memory:", { cacheSize: 2 })?;
    db.exec("create table t (k int, v text)")?;
    for round in 0..3 {
        for k in 0..5 {
            db.exec("insert into t values (?, ?)", k, "r{round}")?;
            let n = db.rows("select count(*) from t where k = {k}")?;
            if round == 2 && k == 4 { print("cache: k=4 count {n[0].int(0)?}"); }
        }
    }
    let all = db.rows("select count(*) from t")?;
    print("cache: total {all[0].int(0)?}");
}

fn main() : void ! sqlite.SqlError {
    print("available {sqlite.available()}");
    let db = sqlite.open(":memory:")?;
    print("{db}");
    players(db)?;
    untyped(db)?;
    errors(db);
    scripts(db)?;
    cache()?;
    // a connection without SQLite's own mutex works as any other
    let fast = sqlite.open(":memory:", { noMutex: true, cacheSize: 2 })?;
    fast.exec("create table t (x int)")?;
    for i in 1..=4 { fast.exec("insert into t values (?)", i)?; }
    print("noMutex: {fast.rows("select sum(x) as total, count(*) as n from t")?}");
    let copy = db;
    db.close();
    print("{copy}");
    match copy.exec("select 1") {
        Ok(n) => print("??"),
        Err(e) => show(e),
    }
}
