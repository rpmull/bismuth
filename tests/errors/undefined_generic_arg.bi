// An undefined argument checks as void; a generic call must not be
// instantiated with it, or its body reports errors inside the callee
// (here std's sqlite Binder.put) under the real mistake (#322).
// error: 15:28: error: undefined: hp
// error: 15:32: error: undefined: id
// error: 16:18: error: undefined: name
// error: 3 error(s)
import std.db.sqlite;

fn pair<A, B>(A a, B b) : int { a.size() + b.size() }

fn main() : void ! sqlite.SqlError {
    let db = sqlite.open(":memory:")?;
    // two errors, not two more from std/db/sqlite
    db.exec("select ?, ?", hp, id)?;
    print("{pair(name, 1)}");
}
