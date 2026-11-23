// sqlite on Windows: winsqlite3.dll, which Windows 10 and 11 ship in
// System32, else a sqlite3.dll on the DLL search path; or with useBundled
// the SQLite bic builds from third_party/sqlite (with a C compiler for
// x86_64-windows-gnu, such as zig cc or mingw-w64's gcc) and links into the
// program.

fn sqliteLibNames() : List<str> { ["winsqlite3.dll", "sqlite3.dll"] }

// The functions of the bundled SQLite (cbuild's "sqlite3" recipe). They are
// linked only into programs that call useBundled, which takes their
// addresses.
@link(static: "sqlite3") unsafe extern c fn sqlite3_open_v2(*u8 name, *u8 db, i32 flags, *u8 vfs) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_close_v2(*u8 db) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_extended_result_codes(*u8 db, i32 on) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_busy_timeout(*u8 db, i32 ms) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_errmsg(*u8 db) : *u8;
@link(static: "sqlite3") unsafe extern c fn sqlite3_errstr(i32 rc) : *u8;
@link(static: "sqlite3") unsafe extern c fn sqlite3_extended_errcode(*u8 db) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_libversion() : *u8;
@link(static: "sqlite3") unsafe extern c fn sqlite3_prepare_v2(*u8 db, *u8 sql, i32 n, *u8 stmt, *u8 tail) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_step(*u8 st) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_reset(*u8 st) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_clear_bindings(*u8 st) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_finalize(*u8 st) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_bind_parameter_count(*u8 st) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_bind_int64(*u8 st, i32 i, i64 v) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_bind_double(*u8 st, i32 i, f64 v) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_bind_text(*u8 st, i32 i, *u8 p, i32 n, *u8 dtor) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_bind_blob(*u8 st, i32 i, *u8 p, i32 n, *u8 dtor) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_bind_null(*u8 st, i32 i) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_column_count(*u8 st) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_column_name(*u8 st, i32 i) : *u8;
@link(static: "sqlite3") unsafe extern c fn sqlite3_column_type(*u8 st, i32 i) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_column_int64(*u8 st, i32 i) : i64;
@link(static: "sqlite3") unsafe extern c fn sqlite3_column_double(*u8 st, i32 i) : f64;
@link(static: "sqlite3") unsafe extern c fn sqlite3_column_text(*u8 st, i32 i) : *u8;
@link(static: "sqlite3") unsafe extern c fn sqlite3_column_blob(*u8 st, i32 i) : *u8;
@link(static: "sqlite3") unsafe extern c fn sqlite3_column_bytes(*u8 st, i32 i) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_changes(*u8 db) : i32;
@link(static: "sqlite3") unsafe extern c fn sqlite3_last_insert_rowid(*u8 db) : i64;
@link(static: "sqlite3") unsafe extern c fn sqlite3_get_autocommit(*u8 db) : i32;

// bundledApi is the bundled SQLite's functions.
fn bundledApi() : *Api unsafe {
    let a = mem.cast<Api>(core.calloc(1, sizeof(Api)));
    a[0].lib = mem.null<u8>();
    a[0].open = core.bitcast<SqFnOpen>(core.fnAddr(sqlite3_open_v2));
    a[0].close = core.bitcast<SqFnP>(core.fnAddr(sqlite3_close_v2));
    a[0].extendedCodes = core.bitcast<SqFnPI>(core.fnAddr(sqlite3_extended_result_codes));
    a[0].busyTimeout = core.bitcast<SqFnPI>(core.fnAddr(sqlite3_busy_timeout));
    a[0].errmsg = core.bitcast<SqFnPS>(core.fnAddr(sqlite3_errmsg));
    a[0].errstr = core.bitcast<SqFnIS>(core.fnAddr(sqlite3_errstr));
    a[0].errcode = core.bitcast<SqFnP>(core.fnAddr(sqlite3_extended_errcode));
    a[0].libversion = core.bitcast<SqFnVS>(core.fnAddr(sqlite3_libversion));
    a[0].prepare = core.bitcast<SqFnPrep>(core.fnAddr(sqlite3_prepare_v2));
    a[0].step = core.bitcast<SqFnP>(core.fnAddr(sqlite3_step));
    a[0].reset = core.bitcast<SqFnP>(core.fnAddr(sqlite3_reset));
    a[0].clearBindings = core.bitcast<SqFnP>(core.fnAddr(sqlite3_clear_bindings));
    a[0].finalize = core.bitcast<SqFnP>(core.fnAddr(sqlite3_finalize));
    a[0].paramCount = core.bitcast<SqFnP>(core.fnAddr(sqlite3_bind_parameter_count));
    a[0].bindInt = core.bitcast<SqFnBindI64>(core.fnAddr(sqlite3_bind_int64));
    a[0].bindDouble = core.bitcast<SqFnBindF64>(core.fnAddr(sqlite3_bind_double));
    a[0].bindText = core.bitcast<SqFnBindBuf>(core.fnAddr(sqlite3_bind_text));
    a[0].bindBlob = core.bitcast<SqFnBindBuf>(core.fnAddr(sqlite3_bind_blob));
    a[0].bindNull = core.bitcast<SqFnPI>(core.fnAddr(sqlite3_bind_null));
    a[0].columnCount = core.bitcast<SqFnP>(core.fnAddr(sqlite3_column_count));
    a[0].columnName = core.bitcast<SqFnColS>(core.fnAddr(sqlite3_column_name));
    a[0].columnType = core.bitcast<SqFnPI>(core.fnAddr(sqlite3_column_type));
    a[0].columnInt = core.bitcast<SqFnColI64>(core.fnAddr(sqlite3_column_int64));
    a[0].columnDouble = core.bitcast<SqFnColF64>(core.fnAddr(sqlite3_column_double));
    a[0].columnText = core.bitcast<SqFnColS>(core.fnAddr(sqlite3_column_text));
    a[0].columnBlob = core.bitcast<SqFnColS>(core.fnAddr(sqlite3_column_blob));
    a[0].columnBytes = core.bitcast<SqFnPI>(core.fnAddr(sqlite3_column_bytes));
    a[0].changes = core.bitcast<SqFnP>(core.fnAddr(sqlite3_changes));
    a[0].lastInsertRowid = core.bitcast<SqFnPL>(core.fnAddr(sqlite3_last_insert_rowid));
    a[0].autocommit = core.bitcast<SqFnP>(core.fnAddr(sqlite3_get_autocommit));
    a
}
