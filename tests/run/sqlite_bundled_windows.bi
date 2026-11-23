// std.db.sqlite with the SQLite bic builds from third_party/sqlite and
// links into the Windows executable (sqlite.useBundled), in place of
// winsqlite3.dll: its version is the vendored one, FTS5, R*Tree and the
// math functions are built in, and a database file goes through SQLite's
// Windows VFS (files, locks, the rollback journal and WAL). Building it
// takes a C compiler for x86_64-windows-gnu (zig cc, or mingw-w64's gcc;
// docs/c-interop.md).
import std.db.sqlite;
import std.io.fs;
import std.os;

struct Item {
    int id;
    str name;
    f64 price;
}

fn inMemory() : void ! sqlite.SqlError {
    let db = sqlite.open(":memory:")?;
    db.exec("create table t (x int, y text)")?;
    db.exec("insert into t values (?, ?)", 1, "one")?;
    db.exec("insert into t values (?, ?)", 2, "two")?;
    for r in db.rows("select x, y, sqrt(16.0) as s, log2(8.0) as l from t order by x")? { print("{r}"); }
    db.exec("create virtual table docs using fts5(body)")?;
    db.exec("insert into docs values ('static linking of sqlite'), ('dynamic loading'), ('linking on windows')")?;
    for r in db.rows("select body from docs where docs match 'linking' order by rowid")? { print("{r}"); }
    db.exec("create virtual table boxes using rtree(id, x0, x1)")?;
    db.exec("insert into boxes values (1, 0.0, 1.0), (2, 5.0, 6.0)")?;
    for r in db.rows("select id from boxes where x1 >= 0.5 and x0 <= 0.5")? { print("rtree {r}"); }
    // printf, date and time, JSON: the C runtime's formatting and clock
    for r in db.rows("select printf('%5.2f|%-4s|%03d', 3.14159, 'ab', 7) as p, json_object('a', 1, 'b', 'x') as j")? { print("{r}"); }
    let now = db.rows("select strftime('%Y', 'now') + 0 as year")?;
    let year = now[0].int(0)?;
    print("year is recent {year >= 2026}");
}

fn onDisk(str path) : void ! sqlite.SqlError {
    let db = sqlite.open(path)?;
    db.exec("pragma journal_mode = wal")?;
    db.exec("create table items (id integer primary key, name text not null, price real)")?;
    let tx = db.begin()?;
    var i = 1;
    while i <= 200 {
        db.exec("insert into items (name, price) values (?, ?)", "item {i}", f64(i) * 0.25)?;
        i += 1;
    }
    tx.commit()?;
    let cheap = db.query<Item>("select id, name, price from items where price < ? order by id", 1.0)?;
    for it in cheap { print("  {it.id} {it.name} {it.price:.2}"); }
    let n = db.rows("select count(*) as n, sum(price) as total from items")?;
    let count = n[0].int(0)?;
    let total = n[0].f64(1)?;
    print("count {count} total {total:.2}");
    db.close();
    // opened again: the rows were written to the file
    let again = sqlite.open(path)?;
    let back = again.rows("select name from items where id = 200")?;
    let last = back[0].str(0)?;
    print("reopened {last}");
    again.close();
}

fn main() : void ! sqlite.SqlError {
    sqlite.useBundled();
    print("available {sqlite.available()} version {sqlite.version()}");
    inMemory()?;
    let dir = os.env("TEMP") ?? ".";
    let path = "{dir}\\bismuth_sqlite_bundled_{os.pid()}.db";
    for f in [path, "{path}-wal", "{path}-shm", "{path}-journal"] { fs.remove(f).or(()); }
    let r = onDisk(path);
    for f in [path, "{path}-wal", "{path}-shm", "{path}-journal"] { fs.remove(f).or(()); }
    r?;
    print("file removed {!fs.exists(path)}");
}
