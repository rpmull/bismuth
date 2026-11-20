// sqlite on Linux: the distribution's libsqlite3 (Debian and Ubuntu:
// libsqlite3-0; Fedora: sqlite-libs).

fn sqliteLibNames() : List<str> { ["libsqlite3.so.0", "libsqlite3.so"] }
