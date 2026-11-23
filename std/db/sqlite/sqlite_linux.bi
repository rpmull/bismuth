// sqlite on Linux: the distribution's libsqlite3 (Debian and Ubuntu:
// libsqlite3-0; Fedora: sqlite-libs), or with useBundled the SQLite bic
// builds from third_party/sqlite and links into the program
// (sqlite_unix.bi).

fn sqliteLibNames() : List<str> { ["libsqlite3.so.0", "libsqlite3.so"] }
