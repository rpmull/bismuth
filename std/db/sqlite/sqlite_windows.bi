// sqlite on Windows: winsqlite3.dll, which Windows 10 and 11 ship in
// System32, else a sqlite3.dll on the DLL search path.

fn sqliteLibNames() : List<str> { ["winsqlite3.dll", "sqlite3.dll"] }

// bundledApi: bic links bundled C libraries into Linux executables only so
// far, so useBundled keeps the system's winsqlite3.dll, which every
// Windows 10 and 11 has.
fn bundledApi() : *Api unsafe { mem.null<Api>() }
