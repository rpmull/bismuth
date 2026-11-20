// Without SQLite (tests/sqlite_test.go runs this with BISMUTH_LIBSQLITE
// naming a missing file), opening a database fails cleanly with code
// UNAVAILABLE.
import std.db.sqlite;

fn main() {
    print("available {sqlite.available()} version [{sqlite.version()}]");
    match sqlite.open(":memory:") {
        Ok(db) => print("opened??"),
        Err(e) => print("open: {e.code == sqlite.UNAVAILABLE} {e.message}"),
    }
    print("{sqlite.open("x.db")}");
}
