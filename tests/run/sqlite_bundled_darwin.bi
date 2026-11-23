// The SQLite bic builds from third_party/sqlite and links into a macOS
// executable (sqlite.useBundled, Mach-O objects merged by
// compiler/mmacho/machobj.bi): its version is the vendored one, not the
// older libsqlite3.dylib macOS ships, and FTS5, R*Tree and the math
// functions are built in. A database file exercises the OS layer (open,
// pread, pwrite, fcntl locks, fsync) bound to libSystem.
import std.db.sqlite;
import std.io.fs;
import std.os;

struct Row {
    int id;
    str name;
}

fn main() : void ! sqlite.SqlError {
    sqlite.useBundled();
    print("available {sqlite.available()} version {sqlite.version()}");
    let db = sqlite.open(":memory:")?;
    db.exec("create table t (x int, y text)")?;
    db.exec("insert into t values (?, ?)", 1, "one")?;
    db.exec("insert into t values (?, ?)", 2, "two")?;
    for r in db.rows("select x, y, sqrt(16.0) as s from t order by x")? { print("{r}"); }
    db.exec("create virtual table docs using fts5(body)")?;
    db.exec("insert into docs values ('static linking of sqlite'), ('dynamic loading')")?;
    for r in db.rows("select body from docs where docs match 'static'")? { print("{r}"); }
    db.exec("create virtual table boxes using rtree(id, x0, x1)")?;
    print("{db.exec("insert into boxes values (1, 0.0, 1.0)")?} box");

    let dir = os.env("TMPDIR") ?? "/tmp";
    let path = fs.joinPath(dir, "bic-sqlite-bundled-{os.pid()}.db");
    fs.remove(path).or(());
    {
        let f = sqlite.open(path)?;
        f.exec("create table people (id integer primary key, name text)")?;
        let tx = f.begin()?;
        for i in 1..=100 { f.exec("insert into people (name) values (?)", "p{i}")?; }
        tx.commit()?;
        f.close();
    }
    let g = sqlite.open(path)?;
    let rows = g.query<Row>("select id, name from people where id % 25 = 0 order by id")?;
    for r in rows { print("{r.id} {r.name}"); }
    g.close();
    fs.remove(path).or(());
}
