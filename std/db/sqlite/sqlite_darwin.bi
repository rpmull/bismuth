// sqlite on macOS: the system's libsqlite3, or Homebrew's.

fn sqliteLibNames() : List<str> {
    [
        "/usr/lib/libsqlite3.dylib",
        "libsqlite3.dylib",
        "/opt/homebrew/opt/sqlite/lib/libsqlite3.dylib",
        "/usr/local/opt/sqlite/lib/libsqlite3.dylib",
    ]
}

// bundledApi: bic links bundled C libraries into Linux executables only so
// far, so useBundled keeps the system's libsqlite3.dylib, which every
// macOS has.
fn bundledApi() : *Api unsafe { mem.null<Api>() }
