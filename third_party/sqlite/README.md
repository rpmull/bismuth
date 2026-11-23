# SQLite 3.54.1, the amalgamation

`sqlite3.c` and `sqlite3.h` are SQLite's amalgamation, unmodified: version
3.54.1, check-in `555e07ef33f69a0957d24d8e555b702464a131d6f1607f4c3c1e4551e8e6ca76`
(2026-10-16). SQLite is in the public domain (https://sqlite.org/copyright.html).

bic builds it for programs that call `sqlite.useBundled()` (std.db.sqlite)
and links it into them: the recipe `sqlite3` in `compiler/cbuild.bi` compiles
`sqlite3.c` with the build machine's C compiler and these options, and caches
the object:

    -O2 -fPIC -DSQLITE_THREADSAFE=1 -DSQLITE_OMIT_LOAD_EXTENSION -DHAVE_USLEEP=1
    -DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_RTREE -DSQLITE_ENABLE_MATH_FUNCTIONS
    -DSQLITE_ENABLE_COLUMN_METADATA

For Windows the compiler is one for `x86_64-windows-gnu` (zig cc, or
mingw-w64's gcc), with `-D__MSVCRT_VERSION__=0xE00 -D__USE_MINGW_ANSI_STDIO=0`
in place of `-fPIC`.

| File | SHA-256 |
|---|---|
| `sqlite3.c` | `0c657666d819f261cc4007526ad57e1669de9949df7a8ea847aa284a2bf0ee52` |
| `sqlite3.h` | `d6c84557261893439b341d2e6c35187ae3ea24fbfd843ad94616f72d89242b8c` |

## Updating

Download the amalgamation zip of the new release from
https://sqlite.org/download.html (for 3.54.1:
`https://sqlite.org/2026/sqlite-amalgamation-3540100.zip`; check its SHA3-256
against the one on the download page), and replace `sqlite3.c` and
`sqlite3.h` with the zip's. Update the version, check-in and hashes above.

These copies came from the `libsqlite3-sys` 0.40.0 crate on crates.io, whose
`sqlite3/` directory carries the official amalgamation unchanged (sqlite.org
was not reachable from the machine that vendored it); the version and
check-in in `sqlite3.h` match the 3.54.1 release.
