import std.db.sqlite;

// SQLite (the bundled amalgamation) in memory: 200,000 inserts in one
// transaction, an index, point lookups, a grouped query and updates.
struct Row { int id; str name; int points; }
struct Agg { int bucket; int total; int n; }

fn main() : void ! sqlite.SqlError {
    sqlite.useBundled();
    let db = sqlite.open(":memory:")?;
    db.exec("create table scores (id integer primary key, name text, points int, bucket int)")?;
    let tx = db.begin()?;
    var seed = 42;
    for i in 0..200000 {
        seed = (seed * 1103515245 + 12345) % 2147483648;
        db.exec("insert into scores values (?, ?, ?, ?)", i, "player{seed % 5000}", seed % 100000, i % 64)?;
    }
    tx.commit()?;
    db.exec("create index scores_name on scores (name)")?;
    var total = 0;
    for i in 0..20000 {
        for r in db.query<Row>("select id, name, points from scores where name = ? limit 3", "player{i % 5000}")? {
            total += r.points + r.name.len();
        }
    }
    for a in db.query<Agg>("select bucket, sum(points) as total, count(*) as n from scores group by bucket order by bucket")? {
        total += a.total % 1000 + a.n;
    }
    let changed = db.exec("update scores set points = points + 1 where bucket < 16")?;
    for r in db.query<Row>("select id, name, points from scores order by points desc, id limit 10")? { total += r.id; }
    print("{total} {changed}");
}
