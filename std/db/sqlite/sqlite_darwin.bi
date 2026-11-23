// sqlite on macOS: the system's libsqlite3, or Homebrew's, or with
// useBundled the SQLite bic builds from third_party/sqlite and links into
// the program (sqlite_unix.bi).

fn sqliteLibNames() : List<str> {
    [
        "/usr/lib/libsqlite3.dylib",
        "libsqlite3.dylib",
        "/opt/homebrew/opt/sqlite/lib/libsqlite3.dylib",
        "/usr/local/opt/sqlite/lib/libsqlite3.dylib",
    ]
}
