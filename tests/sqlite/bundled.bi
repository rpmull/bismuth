// The SQLite bic builds from third_party/sqlite and links in
// (sqlite.useBundled), with BISMUTH_LIBSQLITE naming a missing file: the
// system's library is not loaded.
import std.db.sqlite;

fn main() : void ! sqlite.SqlError {
    sqlite.useBundled();
    print("available {sqlite.available()} version {sqlite.version()}");
    let db = sqlite.open(":memory:")?;
    db.exec("create table t (x int, y text)")?;
    db.exec("insert into t values (?, ?)", 1, "one")?;
    db.exec("insert into t values (?, ?)", 2, "two")?;
    for r in db.rows("select x, y, sqrt(16.0) as s from t order by x")? { print("{r}"); }
    // FTS5 and R*Tree are built in
    db.exec("create virtual table docs using fts5(body)")?;
    db.exec("insert into docs values ('static linking of sqlite'), ('dynamic loading')")?;
    for r in db.rows("select body from docs where docs match 'static'")? { print("{r}"); }
    db.exec("create virtual table boxes using rtree(id, x0, x1)")?;
    print("{db.exec("insert into boxes values (1, 0.0, 1.0)")?} box");
}
