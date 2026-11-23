# Databases with SQLite

`std.db.sqlite` stores data in SQLite databases: a file, or memory. It
uses the SQLite library that comes with the system, loaded when a program
first opens a database, so building needs nothing extra:

| OS | Library |
|---|---|
| Linux | `libsqlite3.so.0`, else `libsqlite3.so` (Debian and Ubuntu: `libsqlite3-0`, usually installed already; Fedora: `sqlite-libs`) |
| macOS | `/usr/lib/libsqlite3.dylib`, part of the system; else Homebrew's |
| Windows 10 and 11 | `winsqlite3.dll` in System32, part of the system; else a `sqlite3.dll` on the DLL search path |

`BISMUTH_LIBSQLITE` names another library file. Without one,
`sqlite.open` returns an error with code `sqlite.UNAVAILABLE` (and
`sqlite.available()` is false), and the rest of the program keeps working.

The full reference is in
[`docs/stdlib.md`](../docs/stdlib.md#sqlite).

## A complete program

```bismuth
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
```

```
refused: 99999 is not believable
ryan: 1200 (red)
alex: 900 (no clan)
2 scores, 2100 points
error 1299: NOT NULL constraint failed: scores.points
```

## Opening

```bismuth
let db = sqlite.open("game.db")?;                          // created if missing
let ro = sqlite.open("game.db", { readOnly: true })?;
let mem = sqlite.open(":memory:")?;
let tight = sqlite.open("game.db", { create: false, busyTimeout: 1.s, cacheSize: 8 })?;
```

A `sqlite.Db` is a handle, like a socket: copies share one connection, and
it closes when the last copy goes away, or for all of them at
`db.close()`. Use a connection from one thread at a time; open one per
thread when several need the database.

## Statements and parameters

`exec`, `query` and `rows` take the SQL and then up to eight values, bound
in order to its `?` placeholders. Values are never pasted into the SQL
text, so quotes in them are harmless.

| Bismuth | SQLite |
|---|---|
| `int`, `i32`, `u8`, ... (`u64` as its bits) | INTEGER |
| `f64`, `f32` | REAL |
| `bool` | INTEGER 0 or 1 |
| `str` | TEXT |
| `List<u8>` | BLOB |
| a null `T?`, `sqlite.Value.Null` | NULL |

A literal like `4.5` is an `f32` (`float`); write `4.5f64`, or pass an
`f64` variable, when the exact double matters.

Each SQL text is prepared once and kept in the connection's cache (32
statements by default), so running the same statement in a loop costs a
bind and a step, not a parse. `exec` without parameters can run several
statements separated by `;`, which suits creating tables.

`exec` returns how many rows changed; `db.lastInsertId()` is the rowid of
the last insert.

## Rows into structs

`db.query<T>(sql, ...)` reads each row into a `T`. Fields take the columns
of the same name (exact, else ignoring ASCII case; use `as` to rename);
extra columns are ignored.

| Field type | Column |
|---|---|
| integers | INTEGER, checked to fit (300 into a `u8` is an error) |
| `f64`, `f32` | REAL or INTEGER |
| `bool` | INTEGER, nonzero is true |
| `str` | TEXT |
| `List<u8>` | BLOB, or TEXT's bytes |
| `T?` of any of these | the same, and NULL is null; the column may also be missing |

A NULL in a field that isn't nullable, a column of the wrong type, or a
missing column is a `SqlError` with code `sqlite.MISMATCH` or
`sqlite.RANGE`, never a crash. The struct must be a plain one (no
`virtual fn`, not `packed`). The compiler describes the struct's fields to
the library with `core.fields<T>()`, and the match of fields to columns is
worked out once per statement.

## Untyped rows

`db.rows(sql, ...)` gives a `List<sqlite.Row>`. Read a column by index
(from 0) or by name:

```bismuth
for r in db.rows("select name, points, clan from scores")? {
    let name = r.str("name")?;          // str, an error if NULL
    let pts = r.int(1)?;                // int
    let clan = r.strOrNull("clan")?;    // str?, null for NULL
    print("{r}");                       // {name: 'ryan', points: 1200, clan: 'red'}
}
```

The reads are `int`, `f64`, `str`, `blob` and `bool`, each with an
`...OrNull` form; `value(c)` gives a `sqlite.Value` (`Null`, `Int`,
`Real`, `Text`, `Blob`), and `columns()` the names.

## Transactions

`db.begin()` starts a transaction and returns a `sqlite.Tx`. It must end
with `tx.commit()` or `tx.rollback()`; if the last copy of the `Tx` goes
away first, it rolls back. So an error that leaves the function through `?`
undoes the work without any cleanup code. `begin` inside an open
transaction makes a savepoint, which commits into the outer transaction or
rolls back on its own; the inner one must end first.

## Prepared statements by hand

For a statement run many times with different values, or rows read one at
a time:

```bismuth
let ins = db.prepare("insert into scores (name, points) values (?, ?)")?;
for p in players {
    ins.bind(1, p.name)?;
    ins.bind(2, p.points)?;
    ins.exec()?;
}

let q = db.prepare("select name, points, clan from scores order by points desc")?;
while q.step()? {
    let s = q.get<Score>()?;            // or q.row()? for a Row
    if s.points < 100 { break; }
}
```

The statement is finalized when its last copy goes away.

## Errors

Every call returns `T ! sqlite.SqlError`: `code` is SQLite's extended
result code (`sqlite.CONSTRAINT_UNIQUE` is 2067), `primary()` its primary
code (`sqlite.CONSTRAINT`, 19), and `message` SQLite's text, such as
`UNIQUE constraint failed: players.name`. The constants for the common
codes are in the module.

Not yet: user-defined SQL functions, the backup and blob I/O APIs,
interrupting a running statement (`sqlite3_interrupt`), and sharing one
connection between threads. On Linux, Windows and macOS, `sqlite.useBundled()`
builds SQLite into the program, so it needs no library on the host (a C
compiler is needed once, at build time: for Windows one for
`x86_64-windows-gnu`, such as `zig cc`; see
[docs/stdlib.md](../docs/stdlib.md#sqlite)).
