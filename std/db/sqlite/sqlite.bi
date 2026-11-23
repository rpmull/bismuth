// sqlite: SQLite databases through the system's SQLite library, loaded at
// run time with dl (libsqlite3.so.0 on Linux, libsqlite3.dylib on macOS,
// winsqlite3.dll on Windows 10 and 11), so programs build without it and
// need it only when they open a database. BISMUTH_LIBSQLITE names another
// file. Without a library, open returns SqlError with code UNAVAILABLE.
//
// A program that calls useBundled() instead has SQLite built in: bic
// compiles the amalgamation in third_party/sqlite with the build machine's
// C compiler (once; the object is cached) and links it statically, so the
// executable needs no libsqlite3 (Linux, macOS and Windows; without it the
// system's SQLite is loaded).
//
//   let db = sqlite.open("game.db")?;
//   db.exec("create table if not exists scores (name text, points int)")?;
//   db.exec("insert into scores values (?, ?)", "ryan", 1200)?;
//   for s in db.query<Score>("select name, points from scores where points > ?", 1000)? { ... }
//
// A Db is a handle: copies share the connection, which closes when the
// last copy goes away (or on close()). Statements run through a cache of
// prepared statements keyed by their SQL text. Use a Db from one thread at
// a time; open a connection per thread for more.
//
// Which library files are tried is per OS (sqlite_linux.bi,
// sqlite_darwin.bi, sqlite_windows.bi).

import std.interop.dl;
import std.os;

// SqlError is SQLite's extended result code and message, or one of this
// module's codes for errors SQLite does not report itself (UNAVAILABLE,
// and MISMATCH or RANGE for values and columns that don't fit).
struct SqlError {
    int code;
    str message;

    // primary is the result code without its extended part (CONSTRAINT for
    // CONSTRAINT_UNIQUE).
    fn primary(view self) : int { self.code < 0 ? self.code : self.code & 255 }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("{self.message} (sqlite code {self.code})"); }
}

// Result codes (https://sqlite.org/rescode.html) and this module's own.
const UNAVAILABLE = -1;       // no SQLite library could be loaded
const OK = 0;
const ERROR = 1;
const INTERNAL = 2;
const PERM = 3;
const ABORT = 4;
const BUSY = 5;
const LOCKED = 6;
const NOMEM = 7;
const READONLY = 8;
const INTERRUPT = 9;
const IOERR = 10;
const CORRUPT = 11;
const NOTFOUND = 12;
const FULL = 13;
const CANTOPEN = 14;
const PROTOCOL = 15;
const EMPTY = 16;
const SCHEMA = 17;
const TOOBIG = 18;
const CONSTRAINT = 19;
const MISMATCH = 20;          // also: a value doesn't fit the type asked for
const MISUSE = 21;            // also: a closed database, a finished transaction
const NOLFS = 22;
const AUTH = 23;
const FORMAT = 24;
const RANGE = 25;             // also: no such column, wrong number of parameters
const NOTADB = 26;
const CONSTRAINT_CHECK = 275;
const CONSTRAINT_FOREIGNKEY = 787;
const CONSTRAINT_NOTNULL = 1299;
const CONSTRAINT_PRIMARYKEY = 1555;
const CONSTRAINT_UNIQUE = 2067;

// Options for open. Every field has a default.
struct Options {
    bool readOnly = false;       // SQLITE_OPEN_READONLY instead of READWRITE
    bool create = true;          // create the file if it is missing
    bool uri = false;            // the name is a file: URI
    Duration busyTimeout = 5.s;  // wait this long for a locked database
    int cacheSize = 32;          // prepared statements kept per connection
    // noMutex opens the connection with SQLITE_OPEN_NOMUTEX: SQLite takes
    // no lock of its own on each call through it (multi-thread mode), as
    // rusqlite opens every connection. A Db is for one thread at a time
    // anyway (its statement cache is not locked), so the connection's
    // mutex is pure cost; leave it on for a Db that C code or a callback
    // may use from another thread at the same time.
    bool noMutex = false;
}

// Value is one column of an untyped row, or a parameter to bind.
enum Value {
    Null,
    Int(int v),
    Real(f64 v),
    Text(str v),
    Blob(List<u8> v),
}

impl Value {
    // typeName is SQLite's name for the value's storage class.
    fn typeName(view self) : str {
        match self {
            Null => "NULL",
            Int(v) => "INTEGER",
            Real(v) => "REAL",
            Text(v) => "TEXT",
            Blob(v) => "BLOB",
        }
    }

    fn isNull(view self) : bool {
        match self {
            Null => true,
            _ => false,
        }
    }

    // sql renders the value as an SQL literal: NULL, 42, 4.5, 'it''s', x'01ff'.
    fn sql(view self) : str {
        match self {
            Null => "NULL",
            Int(v) => "{v}",
            Real(v) => "{v}",
            Text(v) => "'{v.replace("'", "''")}'",
            Blob(v) => {
                var b = StrBuf.new();
                ref b.write("x'");
                for x in v { ref b.write("{x:02x}"); }
                ref b.write("'");
                ref b.take()
            },
        }
    }
}

// ---------------------------------------------------------------- the C API

type SqFnOpen = extern c fn(*u8, *u8, i32, *u8) : i32;
type SqFnP = extern c fn(*u8) : i32;
type SqFnPI = extern c fn(*u8, i32) : i32;
type SqFnPS = extern c fn(*u8) : *u8;
type SqFnIS = extern c fn(i32) : *u8;
type SqFnVS = extern c fn() : *u8;
type SqFnPrep = extern c fn(*u8, *u8, i32, *u8, *u8) : i32;
type SqFnBindI64 = extern c fn(*u8, i32, i64) : i32;
type SqFnBindF64 = extern c fn(*u8, i32, f64) : i32;
type SqFnBindBuf = extern c fn(*u8, i32, *u8, i32, *u8) : i32;
type SqFnColS = extern c fn(*u8, i32) : *u8;
type SqFnColI64 = extern c fn(*u8, i32) : i64;
type SqFnColF64 = extern c fn(*u8, i32) : f64;
type SqFnPL = extern c fn(*u8) : i64;

// Api is the SQLite functions this module calls, looked up once.
struct Api {
    *u8 lib;
    SqFnOpen open;            // sqlite3_open_v2
    SqFnP close;              // sqlite3_close_v2
    SqFnPI extendedCodes;     // sqlite3_extended_result_codes
    SqFnPI busyTimeout;       // sqlite3_busy_timeout
    SqFnPS errmsg;            // sqlite3_errmsg
    SqFnIS errstr;            // sqlite3_errstr
    SqFnP errcode;            // sqlite3_extended_errcode
    SqFnVS libversion;        // sqlite3_libversion
    SqFnPrep prepare;         // sqlite3_prepare_v2
    SqFnP step;               // sqlite3_step
    SqFnP reset;              // sqlite3_reset
    SqFnP clearBindings;      // sqlite3_clear_bindings
    SqFnP finalize;           // sqlite3_finalize
    SqFnP paramCount;         // sqlite3_bind_parameter_count
    SqFnBindI64 bindInt;      // sqlite3_bind_int64
    SqFnBindF64 bindDouble;   // sqlite3_bind_double
    SqFnBindBuf bindText;     // sqlite3_bind_text
    SqFnBindBuf bindBlob;     // sqlite3_bind_blob
    SqFnPI bindNull;          // sqlite3_bind_null
    SqFnP columnCount;        // sqlite3_column_count
    SqFnColS columnName;      // sqlite3_column_name
    SqFnPI columnType;        // sqlite3_column_type
    SqFnColI64 columnInt;     // sqlite3_column_int64
    SqFnColF64 columnDouble;  // sqlite3_column_double
    SqFnColS columnText;      // sqlite3_column_text
    SqFnColS columnBlob;      // sqlite3_column_blob
    SqFnPI columnBytes;       // sqlite3_column_bytes
    SqFnP changes;            // sqlite3_changes
    SqFnPL lastInsertRowid;   // sqlite3_last_insert_rowid
    SqFnP autocommit;         // sqlite3_get_autocommit
}

const SQLITE_ROW = 100;
const SQLITE_DONE = 101;
const OPEN_READONLY = 1;
const OPEN_READWRITE = 2;
const OPEN_CREATE = 4;
const OPEN_URI = 64;
const OPEN_NOMUTEX = 32768;
const T_INTEGER = 1;
const T_FLOAT = 2;
const T_TEXT = 3;
const T_BLOB = 4;
const T_NULL = 5;

// apiCell: [0] state (0 untried, 1 loading, 2 ready, 3 unavailable), [1] the Api.
fn apiCell() : *int unsafe { mem.cast<int>(core.static<[2]int>("sqlite.api")) }

fn symOf<T>(*u8 lib, str name, ref str missing) : T unsafe {
    let p = dl.Lib { handle: lib }.sym(name);
    if mem.isNull(p) && missing == "" { missing = name; }
    core.bitcast<T>(p)
}

fn libNames() : List<str> {
    let env = os.env("BISMUTH_LIBSQLITE");
    if env != null { return [env]; }
    sqliteLibNames()
}

// loadApi opens the library and looks up every function, or returns null
// if no library has them all.
fn loadApi() : *Api unsafe {
    for name in libNames() {
        let l = dl.open(name);
        if l == null { continue; }
        let s = l.handle;
        let a = mem.cast<Api>(core.calloc(1, sizeof(Api)));
        a[0].lib = s;
        var missing = "";
        a[0].open = symOf(s, "sqlite3_open_v2", ref missing);
        a[0].close = symOf(s, "sqlite3_close_v2", ref missing);
        a[0].extendedCodes = symOf(s, "sqlite3_extended_result_codes", ref missing);
        a[0].busyTimeout = symOf(s, "sqlite3_busy_timeout", ref missing);
        a[0].errmsg = symOf(s, "sqlite3_errmsg", ref missing);
        a[0].errstr = symOf(s, "sqlite3_errstr", ref missing);
        a[0].errcode = symOf(s, "sqlite3_extended_errcode", ref missing);
        a[0].libversion = symOf(s, "sqlite3_libversion", ref missing);
        a[0].prepare = symOf(s, "sqlite3_prepare_v2", ref missing);
        a[0].step = symOf(s, "sqlite3_step", ref missing);
        a[0].reset = symOf(s, "sqlite3_reset", ref missing);
        a[0].clearBindings = symOf(s, "sqlite3_clear_bindings", ref missing);
        a[0].finalize = symOf(s, "sqlite3_finalize", ref missing);
        a[0].paramCount = symOf(s, "sqlite3_bind_parameter_count", ref missing);
        a[0].bindInt = symOf(s, "sqlite3_bind_int64", ref missing);
        a[0].bindDouble = symOf(s, "sqlite3_bind_double", ref missing);
        a[0].bindText = symOf(s, "sqlite3_bind_text", ref missing);
        a[0].bindBlob = symOf(s, "sqlite3_bind_blob", ref missing);
        a[0].bindNull = symOf(s, "sqlite3_bind_null", ref missing);
        a[0].columnCount = symOf(s, "sqlite3_column_count", ref missing);
        a[0].columnName = symOf(s, "sqlite3_column_name", ref missing);
        a[0].columnType = symOf(s, "sqlite3_column_type", ref missing);
        a[0].columnInt = symOf(s, "sqlite3_column_int64", ref missing);
        a[0].columnDouble = symOf(s, "sqlite3_column_double", ref missing);
        a[0].columnText = symOf(s, "sqlite3_column_text", ref missing);
        a[0].columnBlob = symOf(s, "sqlite3_column_blob", ref missing);
        a[0].columnBytes = symOf(s, "sqlite3_column_bytes", ref missing);
        a[0].changes = symOf(s, "sqlite3_changes", ref missing);
        a[0].lastInsertRowid = symOf(s, "sqlite3_last_insert_rowid", ref missing);
        a[0].autocommit = symOf(s, "sqlite3_get_autocommit", ref missing);
        if missing == "" { return a; }
        core.free(mem.cast<u8>(a));
        l.close();
    }
    mem.null<Api>()
}

// api returns the loaded SQLite functions, loading them on first use.
fn api() : *Api ! SqlError unsafe {
    let cell = apiCell();
    loop {
        let st = core.atomicLoad(mem.addr(cell[0]));
        if st == 2 { return mem.cast<Api>(core.bitcast<*u8>(cell[1])); }
        if st == 3 {
            return SqlError { code: UNAVAILABLE, message: "SQLite was not found (tried {libNames().join(", ")})" };
        }
        if st == 0 && core.atomicCas(mem.addr(cell[0]), 0, 1) {
            let a = loadApi();
            if mem.isNull(a) {
                core.atomicStore(mem.addr(cell[0]), 3);
            } else {
                cell[1] = core.bitcast<int>(a);
                core.atomicStore(mem.addr(cell[0]), 2);
            }
            continue;
        }
        core.sleepRaw(100000);
    }
}

// useBundled makes the program use the SQLite linked into it rather than
// load the system's library, and links that SQLite in: calling it anywhere
// in a program is what makes bic build and link third_party/sqlite (on
// Linux, macOS and Windows; without the call the system's SQLite is loaded,
// which every installation has). Call it before the first open; once a
// library is in use it changes nothing.
fn useBundled() unsafe {
    let cell = apiCell();
    loop {
        let st = core.atomicLoad(mem.addr(cell[0]));
        if st == 2 { return; }
        if (st == 0 || st == 3) && core.atomicCas(mem.addr(cell[0]), st, 1) {
            let a = bundledApi();
            if mem.isNull(a) {
                // not bundled on this OS: load the system's library
                core.atomicStore(mem.addr(cell[0]), 0);
                return;
            }
            cell[1] = core.bitcast<int>(a);
            core.atomicStore(mem.addr(cell[0]), 2);
            return;
        }
        core.sleepRaw(100000);
    }
}

// available reports whether a SQLite library could be loaded.
fn available() : bool { api().isOk() }

// version is the loaded SQLite's version ("3.46.1"), or "" without one.
fn version() : str unsafe {
    match api() {
        Ok(a) => cText(a[0].libversion()),
        Err(e) => "",
    }
}

fn cText(*u8 p) : str unsafe { mem.isNull(p) ? "" : core.strFromBytes(p, core.strlen(p)) }

fn dbError(*Api a, *u8 db) : SqlError unsafe {
    SqlError { code: int(a[0].errcode(db)), message: cText(a[0].errmsg(db)) }
}

fn codeError(*Api a, i32 rc, str what) : SqlError unsafe {
    SqlError { code: int(rc), message: "{what}: {cText(a[0].errstr(rc))}" }
}

fn misuse(str what) : SqlError { SqlError { code: MISUSE, message: what } }

// emptyPtr is a valid pointer for empty text and blobs: SQLite binds NULL
// for a null pointer.
fn emptyPtr() : *u8 unsafe { mem.cast<u8>(core.static<[8]u8>("sqlite.empty")) }

// staticDtor and transientDtor are SQLITE_STATIC (the bytes outlive the
// binding) and SQLITE_TRANSIENT (SQLite copies them).
fn staticDtor() : *u8 { mem.null<u8>() }
fn transientDtor() : *u8 unsafe { core.bitcast<*u8>(-1) }

// ---------------------------------------------------------------- opening

// DbBox is a connection's state, shared by the copies of a Db.
struct DbBox {
    int rc;
    *u8 db;                   // the sqlite3*, null once closed
    int cap;                  // statements to cache
    int tick;                 // advances per use, for LRU eviction
    int txDepth;              // open transactions (BEGIN, then savepoints)
    Map<str, int> index;      // SQL text -> slot
    List<Slot> slots;
}

// Slot is a cached prepared statement, and the row plan of the struct it
// was last read into.
struct Slot {
    str sql;
    *u8 st;
    int used;
    bool busy;
    str planDesc;
    List<FieldPlan> plan;
    int planSize;
}

// Db is an open connection. Copies share it.
struct Db {
    priv *DbBox b;
}

// open opens (by default creating) the database file at path, or an
// in-memory database for ":memory:".
fn open(str path, Options opts = {}) : Db ! SqlError unsafe {
    let a = api()?;
    var flags = opts.readOnly ? OPEN_READONLY : OPEN_READWRITE;
    if opts.create && !opts.readOnly { flags = flags | OPEN_CREATE; }
    if opts.uri { flags = flags | OPEN_URI; }
    if opts.noMutex { flags = flags | OPEN_NOMUTEX; }
    var *u8 h = mem.null<u8>();
    let rc = a[0].open(path.cstr(), mem.cast<u8>(mem.addr(h)), i32(flags), mem.null<u8>());
    if rc != 0 {
        if mem.isNull(h) { return codeError(a, rc, "cannot open {path}"); }
        let e = dbError(a, h);
        a[0].close(h);
        return SqlError { code: e.code, message: "cannot open {path}: {e.message}" };
    }
    a[0].extendedCodes(h, 1);
    let ms = opts.busyTimeout.nanos / 1000000;
    a[0].busyTimeout(h, i32.wrap(ms > 2147483647 ? 2147483647 : ms));
    let b = mem.alloc<DbBox>(1);
    mem.write(b, 0, DbBox {
        rc: 1, db: h, cap: opts.cacheSize < 0 ? 0 : opts.cacheSize, tick: 0, txDepth: 0,
        index: Map<str, int>(), slots: List<Slot>(),
    });
    Db { b: b }
}

// Held is a statement in use: a cache slot's, or one of its own (slot -1).
struct Held {
    *u8 st;
    int slot;
}

// isBlank reports whether s[from..] holds nothing but spaces and semicolons.
fn isBlank(view str s, int from) : bool unsafe {
    let p = core.strData(s);
    var i = from;
    while i < s.len {
        let c = p[i];
        if !isSpaceByte(c) && c != 59 { return false; }
        i += 1;
    }
    true
}

// prepareAt compiles the statement at sql[from..] and returns it with the
// offset after it; the statement is null when only spaces or comments remain.
fn prepareAt(*Api a, *u8 db, view str sql, int from) : (*u8, int) ! SqlError unsafe {
    if sql.len - from > 2147483647 { return SqlError { code: TOOBIG, message: "SQL text too long" }; }
    let base = core.strData(sql);
    let start = mem.offset(base, from);
    var *u8 st = mem.null<u8>();
    var *u8 tail = mem.null<u8>();
    let rc = a[0].prepare(db, start, i32.wrap(sql.len - from), mem.cast<u8>(mem.addr(st)), mem.cast<u8>(mem.addr(tail)));
    if rc != 0 { return dbError(a, db); }
    let next = mem.isNull(tail) ? sql.len : core.bitcast<int>(tail) - core.bitcast<int>(base);
    (st, next)
}

// prepareOne compiles sql, which must be one statement.
fn prepareOne(*Api a, *u8 db, view str sql) : *u8 ! SqlError unsafe {
    let (st, next) = prepareAt(a, db, sql, 0)?;
    if mem.isNull(st) { return misuse("no SQL statement in \"{sql}\""); }
    if !isBlank(sql, next) {
        a[0].finalize(st);
        return misuse("statements with parameters run one at a time: \"{sql}\"");
    }
    st
}

// runToEnd steps a statement until it is done, skipping any rows.
fn runToEnd(*Api a, *u8 db, *u8 st) : void ! SqlError unsafe {
    loop {
        let rc = a[0].step(st);
        if rc == SQLITE_DONE { return; }
        if rc != SQLITE_ROW { return dbError(a, db); }
    }
}

impl Db {
    // live returns the API and the sqlite3*, or MISUSE once closed.
    priv fn live(view self) : (*Api, *u8) ! SqlError unsafe {
        let a = api()?;
        let h = self.b[0].db;
        if mem.isNull(h) { return misuse("the database is closed"); }
        (a, h)
    }

    // hold takes sql's statement from the cache, preparing it on a miss.
    priv fn hold(view self, view str sql) : Held ! SqlError unsafe {
        let (a, h) = self.live()?;
        let b = self.b;
        b[0].tick += 1;
        let at = b[0].index.get(sql);
        if at != null {
            let s = b[0].slots.slot(at);
            if !s[0].busy {
                s[0].busy = true;
                s[0].used = b[0].tick;
                return Held { st: s[0].st, slot: at };
            }
            // in use further up the stack: run a copy of its own
            return Held { st: prepareOne(a, h, sql)?, slot: -1 };
        }
        let st = prepareOne(a, h, sql)?;
        Held { st: st, slot: self.adopt(sql, st) }
    }

    // adopt puts a prepared statement in the cache, evicting the least
    // recently used idle one when full, and returns its slot (or -1).
    priv fn adopt(view self, view str sql, *u8 st) : int unsafe {
        let b = self.b;
        if b[0].cap == 0 { return -1; }
        let fresh = Slot { sql: sql, st: st, used: b[0].tick, busy: true, planDesc: "", plan: List<FieldPlan>(), planSize: 0 };
        if b[0].slots.len < b[0].cap {
            ref b[0].slots.push(fresh);
            let i = b[0].slots.len - 1;
            ref b[0].index.set(sql, i);
            return i;
        }
        var victim = -1;
        var oldest = 0;
        for i in 0..b[0].slots.len {
            let s = b[0].slots.slot(i);
            if !s[0].busy && (victim < 0 || s[0].used < oldest) {
                victim = i;
                oldest = s[0].used;
            }
        }
        if victim < 0 { return -1; }
        let s = b[0].slots.slot(victim);
        match api() {
            Ok(a) => a[0].finalize(s[0].st),
            Err(e) => 0,
        };
        ref b[0].index.remove(s[0].sql);
        ref b[0].slots.set(victim, fresh);
        ref b[0].index.set(sql, victim);
        victim
    }

    // release resets a held statement and clears its bindings (which may
    // point at the caller's arguments), or finalizes one of its own.
    priv fn release(view self, Held h) unsafe {
        match api() {
            Ok(a) => {
                if h.slot < 0 {
                    a[0].finalize(h.st);
                    return;
                }
                a[0].reset(h.st);
                a[0].clearBindings(h.st);
                if h.slot < self.b[0].slots.len { self.b[0].slots.slot(h.slot)[0].busy = false; }
            },
            Err(e) => {},
        }
    }

    // expect checks that a statement takes n parameters.
    priv fn expect(view self, Held h, int n) : Binder ! SqlError unsafe {
        let a = api()?;
        let want = int(a[0].paramCount(h.st));
        if want != n { return SqlError { code: RANGE, message: "the statement takes {want} parameter(s), {n} given" }; }
        Binder { a: a, st: h.st, i: 0, rc: 0, copy: false }
    }

    priv fn finish(view self, Held h) : int ! SqlError unsafe {
        let (a, db) = self.live()?;
        runToEnd(a, db, h.st)?;
        int(a[0].changes(db))
    }

    priv fn collect<T>(view self, Held h) : List<T> ! SqlError unsafe {
        let (a, db) = self.live()?;
        let desc = core.fields<T>();
        var out = List<T>();
        if h.slot >= 0 {
            let s = self.b[0].slots.slot(h.slot);
            if s[0].planDesc != desc || desc == "" {
                s[0].plan = buildPlan(a, h.st, desc, core.typeName<T>())?;
                s[0].planDesc = desc;
                s[0].planSize = planSize(desc);
            }
            readAll<T>(a, db, h.st, s[0].plan, s[0].planSize, planLive(desc), ref out)?;
        } else {
            let plan = buildPlan(a, h.st, desc, core.typeName<T>())?;
            readAll<T>(a, db, h.st, plan, planSize(desc), planLive(desc), ref out)?;
        }
        out
    }

    priv fn collectRows(view self, Held h) : List<Row> ! SqlError unsafe {
        let (a, db) = self.live()?;
        var out = List<Row>();
        let cols = columnsOf(a, h.st);
        loop {
            let rc = a[0].step(h.st);
            if rc == SQLITE_DONE { return out; }
            if rc != SQLITE_ROW { return dbError(a, db); }
            ref out.push(readRow(a, h.st, cols));
        }
    }

    // exec runs sql, which may hold several statements separated by `;`,
    // and returns the rows the last one changed.
    fn exec(view self, str sql) : int ! SqlError unsafe {
        let (a, db) = self.live()?;
        if self.b[0].index.has(sql) {
            let held = self.hold(sql)?;
            defer self.release(held);
            return self.finish(held);
        }
        var from = 0;
        var first = true;
        loop {
            let (st, next) = prepareAt(a, db, sql, from)?;
            if mem.isNull(st) { break; }
            if first && isBlank(sql, next) {
                // one statement: keep it for next time
                self.b[0].tick += 1;
                let held = Held { st: st, slot: self.adopt(sql, st) };
                defer self.release(held);
                return self.finish(held);
            }
            first = false;
            match runToEnd(a, db, st) {
                Ok(v) => {},
                Err(e) => {
                    a[0].finalize(st);
                    return e;
                },
            }
            a[0].finalize(st);
            from = next;
        }
        int(a[0].changes(db))
    }

    // exec, query and rows take up to eight parameters after the SQL,
    // bound in order to its ? placeholders (see Binder.put for the types).
    // The SQL is one statement, prepared once and kept in the cache.
    fn exec<A>(view self, str sql, A a) : int ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 1)?;
        ref bd.put(a);
        bd.check()?;
        self.finish(held)
    }

    fn exec<A, B>(view self, str sql, A a, B b) : int ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 2)?;
        ref bd.put(a);
        ref bd.put(b);
        bd.check()?;
        self.finish(held)
    }

    fn exec<A, B, C>(view self, str sql, A a, B b, C c) : int ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 3)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        bd.check()?;
        self.finish(held)
    }

    fn exec<A, B, C, D>(view self, str sql, A a, B b, C c, D d) : int ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 4)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        ref bd.put(d);
        bd.check()?;
        self.finish(held)
    }

    fn exec<A, B, C, D, E>(view self, str sql, A a, B b, C c, D d, E e) : int ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 5)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        ref bd.put(d);
        ref bd.put(e);
        bd.check()?;
        self.finish(held)
    }

    fn exec<A, B, C, D, E, F>(view self, str sql, A a, B b, C c, D d, E e, F f) : int ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 6)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        ref bd.put(d);
        ref bd.put(e);
        ref bd.put(f);
        bd.check()?;
        self.finish(held)
    }

    fn exec<A, B, C, D, E, F, G>(view self, str sql, A a, B b, C c, D d, E e, F f, G g) : int ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 7)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        ref bd.put(d);
        ref bd.put(e);
        ref bd.put(f);
        ref bd.put(g);
        bd.check()?;
        self.finish(held)
    }

    fn exec<A, B, C, D, E, F, G, H>(view self, str sql, A a, B b, C c, D d, E e, F f, G g, H h) : int ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 8)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        ref bd.put(d);
        ref bd.put(e);
        ref bd.put(f);
        ref bd.put(g);
        ref bd.put(h);
        bd.check()?;
        self.finish(held)
    }

    // query reads each row into a T, a struct whose fields take the
    // columns of the same names; nullable fields may lack a column.
    fn query<T>(view self, str sql) : List<T> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 0)?;
        bd.check()?;
        self.collect<T>(held)
    }

    fn query<T, A>(view self, str sql, A a) : List<T> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 1)?;
        ref bd.put(a);
        bd.check()?;
        self.collect<T>(held)
    }

    fn query<T, A, B>(view self, str sql, A a, B b) : List<T> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 2)?;
        ref bd.put(a);
        ref bd.put(b);
        bd.check()?;
        self.collect<T>(held)
    }

    fn query<T, A, B, C>(view self, str sql, A a, B b, C c) : List<T> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 3)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        bd.check()?;
        self.collect<T>(held)
    }

    fn query<T, A, B, C, D>(view self, str sql, A a, B b, C c, D d) : List<T> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 4)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        ref bd.put(d);
        bd.check()?;
        self.collect<T>(held)
    }

    fn query<T, A, B, C, D, E>(view self, str sql, A a, B b, C c, D d, E e) : List<T> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 5)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        ref bd.put(d);
        ref bd.put(e);
        bd.check()?;
        self.collect<T>(held)
    }

    fn query<T, A, B, C, D, E, F>(view self, str sql, A a, B b, C c, D d, E e, F f) : List<T> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 6)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        ref bd.put(d);
        ref bd.put(e);
        ref bd.put(f);
        bd.check()?;
        self.collect<T>(held)
    }

    fn query<T, A, B, C, D, E, F, G>(view self, str sql, A a, B b, C c, D d, E e, F f, G g) : List<T> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 7)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        ref bd.put(d);
        ref bd.put(e);
        ref bd.put(f);
        ref bd.put(g);
        bd.check()?;
        self.collect<T>(held)
    }

    fn query<T, A, B, C, D, E, F, G, H>(view self, str sql, A a, B b, C c, D d, E e, F f, G g, H h) : List<T> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 8)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        ref bd.put(d);
        ref bd.put(e);
        ref bd.put(f);
        ref bd.put(g);
        ref bd.put(h);
        bd.check()?;
        self.collect<T>(held)
    }

    // rows reads each row as an untyped Row.
    fn rows(view self, str sql) : List<Row> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 0)?;
        bd.check()?;
        self.collectRows(held)
    }

    fn rows<A>(view self, str sql, A a) : List<Row> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 1)?;
        ref bd.put(a);
        bd.check()?;
        self.collectRows(held)
    }

    fn rows<A, B>(view self, str sql, A a, B b) : List<Row> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 2)?;
        ref bd.put(a);
        ref bd.put(b);
        bd.check()?;
        self.collectRows(held)
    }

    fn rows<A, B, C>(view self, str sql, A a, B b, C c) : List<Row> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 3)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        bd.check()?;
        self.collectRows(held)
    }

    fn rows<A, B, C, D>(view self, str sql, A a, B b, C c, D d) : List<Row> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 4)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        ref bd.put(d);
        bd.check()?;
        self.collectRows(held)
    }

    fn rows<A, B, C, D, E>(view self, str sql, A a, B b, C c, D d, E e) : List<Row> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 5)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        ref bd.put(d);
        ref bd.put(e);
        bd.check()?;
        self.collectRows(held)
    }

    fn rows<A, B, C, D, E, F>(view self, str sql, A a, B b, C c, D d, E e, F f) : List<Row> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 6)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        ref bd.put(d);
        ref bd.put(e);
        ref bd.put(f);
        bd.check()?;
        self.collectRows(held)
    }

    fn rows<A, B, C, D, E, F, G>(view self, str sql, A a, B b, C c, D d, E e, F f, G g) : List<Row> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 7)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        ref bd.put(d);
        ref bd.put(e);
        ref bd.put(f);
        ref bd.put(g);
        bd.check()?;
        self.collectRows(held)
    }

    fn rows<A, B, C, D, E, F, G, H>(view self, str sql, A a, B b, C c, D d, E e, F f, G g, H h) : List<Row> ! SqlError unsafe {
        let held = self.hold(sql)?;
        defer self.release(held);
        var bd = self.expect(held, 8)?;
        ref bd.put(a);
        ref bd.put(b);
        ref bd.put(c);
        ref bd.put(d);
        ref bd.put(e);
        ref bd.put(f);
        ref bd.put(g);
        ref bd.put(h);
        bd.check()?;
        self.collectRows(held)
    }

    // prepare compiles one statement to bind and step by hand. It is not
    // cached; drop or keep it as needed.
    fn prepare(view self, str sql) : Stmt ! SqlError unsafe {
        let (a, db) = self.live()?;
        let st = prepareOne(a, db, sql)?;
        let b = mem.alloc<StmtBox>(1);
        mem.write(b, 0, StmtBox { rc: 1, db: self, st: st, sql: sql, cols: null, planDesc: "", plan: List<FieldPlan>(), planSize: 0 });
        Stmt { b: b }
    }

    // begin starts a transaction (a savepoint inside another one). It
    // rolls back when its last copy is dropped without commit().
    fn begin(view self) : Tx ! SqlError unsafe {
        let depth = self.b[0].txDepth;
        if depth == 0 {
            self.exec("BEGIN")?;
        } else {
            self.exec("SAVEPOINT bismuth_{depth}")?;
        }
        self.b[0].txDepth = depth + 1;
        let b = mem.alloc<TxBox>(1);
        mem.write(b, 0, TxBox { rc: 1, db: self, depth: depth, done: false });
        Tx { b: b }
    }

    // lastInsertId is the rowid of the most recent successful insert.
    fn lastInsertId(view self) : int unsafe {
        match api() {
            Ok(a) => mem.isNull(self.b[0].db) ? 0 : int(a[0].lastInsertRowid(self.b[0].db)),
            Err(e) => 0,
        }
    }

    // changes is the number of rows the most recent statement changed.
    fn changes(view self) : int unsafe {
        match api() {
            Ok(a) => mem.isNull(self.b[0].db) ? 0 : int(a[0].changes(self.b[0].db)),
            Err(e) => 0,
        }
    }

    // inTransaction reports whether a transaction is open.
    fn inTransaction(view self) : bool unsafe {
        match api() {
            Ok(a) => !mem.isNull(self.b[0].db) && a[0].autocommit(self.b[0].db) == 0,
            Err(e) => false,
        }
    }

    fn isOpen(view self) : bool unsafe { !mem.isNull(self.b[0].db) }

    // close finalizes the cached statements and closes the connection for
    // every copy. Statements from prepare() keep it alive until dropped.
    fn close(view self) unsafe {
        let b = self.b;
        if mem.isNull(b[0].db) { return; }
        match api() {
            Ok(a) => {
                for i in 0..b[0].slots.len { a[0].finalize(b[0].slots.slot(i)[0].st); }
                a[0].close(b[0].db);
            },
            Err(e) => {},
        }
        ref b[0].slots.clear();
        ref b[0].index.clear();
        b[0].db = mem.null<u8>();
    }

    fn clone(view self) : Db unsafe {
        core.atomicAdd(mem.addr(self.b[0].rc), 1);
        Db { b: self.b }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.b[0].rc), -1) == 1 {
            self.close();
            mem.drop(self.b, 0);
            mem.free(self.b);
        }
    }

    fn format(view self, ref StrBuf b, str spec) unsafe { ref b.write(self.isOpen() ? "Db(open)" : "Db(closed)"); }
}

// ---------------------------------------------------------------- binding

// Binder binds parameters in order, remembering the first failure.
struct Binder {
    *Api a;
    *u8 st;
    i32 i;         // the parameter last bound (1-based)
    i32 rc;
    bool copy;     // SQLITE_TRANSIENT: the arguments won't outlive the binding
}

impl Binder {
    priv fn done(ref self, i32 rc) { if rc != 0 && self.rc == 0 { self.rc = rc; } }

    priv fn bindI64(ref self, i64 v) unsafe {
        self.i += 1;
        ref self.done(self.a[0].bindInt(self.st, self.i, v));
    }

    priv fn bindF64(ref self, f64 v) unsafe {
        self.i += 1;
        ref self.done(self.a[0].bindDouble(self.st, self.i, v));
    }

    priv fn bindNull(ref self) unsafe {
        self.i += 1;
        ref self.done(self.a[0].bindNull(self.st, self.i));
    }

    priv fn bindBytes(ref self, *u8 p, int n, bool text) unsafe {
        self.i += 1;
        let i = self.i;
        if n > 2147483647 {
            ref self.done(TOOBIG);
            return;
        }
        let d = n == 0 ? emptyPtr() : p;
        let dtor = self.copy ? transientDtor() : staticDtor();
        if text {
            ref self.done(self.a[0].bindText(self.st, i, d, i32.wrap(n), dtor));
        } else {
            ref self.done(self.a[0].bindBlob(self.st, i, d, i32.wrap(n), dtor));
        }
    }

    priv fn check(view self) : void ! SqlError unsafe {
        if self.rc != 0 { return codeError(self.a, self.rc, "cannot bind parameter {self.i}"); }
    }

    // put binds the next parameter: integers as INTEGER (u64 as its bits),
    // floats as REAL, bool as 0 or 1, str as TEXT, List<u8> as BLOB, null
    // (of a T?, or Value.Null) as NULL.
    fn put(ref self, int v) { ref self.bindI64(v); }
    fn put(ref self, i32 v) { ref self.bindI64(i64(v)); }
    fn put(ref self, i16 v) { ref self.bindI64(i64(v)); }
    fn put(ref self, i8 v) { ref self.bindI64(i64(v)); }
    fn put(ref self, u8 v) { ref self.bindI64(i64(v)); }
    fn put(ref self, u16 v) { ref self.bindI64(i64(v)); }
    fn put(ref self, u32 v) { ref self.bindI64(i64(v)); }
    fn put(ref self, u64 v) { ref self.bindI64(i64.wrap(v)); }
    fn put(ref self, f64 v) { ref self.bindF64(v); }
    fn put(ref self, f32 v) { ref self.bindF64(f64(v)); }
    fn put(ref self, bool v) { ref self.bindI64(v ? 1 : 0); }
    fn put(ref self, str v) unsafe { ref self.bindBytes(core.strData(v), core.strLen(v), true); }
    fn put(ref self, view List<u8> v) unsafe { ref self.bindBytes(mem.cast<u8>(v.asSlice().data()), v.len, false); }
    fn put(ref self, view Value v) {
        match v {
            Null => ref self.bindNull(),
            Int(x) => ref self.bindI64(x),
            Real(x) => ref self.bindF64(x),
            Text(x) => ref self.put(x),
            Blob(x) => ref self.put(x),
        }
    }
    fn put(ref self, int? v) { if v == null { ref self.bindNull(); } else { ref self.put(v); } }
    fn put(ref self, i32? v) { if v == null { ref self.bindNull(); } else { ref self.put(v); } }
    fn put(ref self, i16? v) { if v == null { ref self.bindNull(); } else { ref self.put(v); } }
    fn put(ref self, i8? v) { if v == null { ref self.bindNull(); } else { ref self.put(v); } }
    fn put(ref self, u8? v) { if v == null { ref self.bindNull(); } else { ref self.put(v); } }
    fn put(ref self, u16? v) { if v == null { ref self.bindNull(); } else { ref self.put(v); } }
    fn put(ref self, u32? v) { if v == null { ref self.bindNull(); } else { ref self.put(v); } }
    fn put(ref self, u64? v) { if v == null { ref self.bindNull(); } else { ref self.put(v); } }
    fn put(ref self, f64? v) { if v == null { ref self.bindNull(); } else { ref self.put(v); } }
    fn put(ref self, f32? v) { if v == null { ref self.bindNull(); } else { ref self.put(v); } }
    fn put(ref self, bool? v) { if v == null { ref self.bindNull(); } else { ref self.put(v); } }
    fn put(ref self, str? v) { if v == null { ref self.bindNull(); } else { ref self.put(v); } }
    fn put(ref self, view List<u8>? v) { if v == null { ref self.bindNull(); } else { ref self.put(v); } }
}

// ---------------------------------------------------------------- rows into structs

// Kind is a field type a column can be read into.
enum Kind { I8, I16, I32, I64, U8, U16, U32, U64, F32, F64, Bool, Text, Bytes }

// FieldPlan reads one column into one field.
struct FieldPlan {
    str name;
    int off;
    Kind kind;
    bool opt;     // the field is T?: NULL (or no such column) leaves it null
    i32 col;      // -1: no column of that name
}

fn kindOf(view str t) : Kind? {
    if t == "i64" { return Kind.I64; }
    if t == "i32" { return Kind.I32; }
    if t == "i16" { return Kind.I16; }
    if t == "i8" { return Kind.I8; }
    if t == "u8" { return Kind.U8; }
    if t == "u16" { return Kind.U16; }
    if t == "u32" { return Kind.U32; }
    if t == "u64" { return Kind.U64; }
    if t == "f64" { return Kind.F64; }
    if t == "f32" { return Kind.F32; }
    if t == "bool" { return Kind.Bool; }
    if t == "str" { return Kind.Text; }
    if t == "List<u8>" { return Kind.Bytes; }
    null
}

// planSize is the struct size from core.fields' first line.
fn planSize(view str desc) : int {
    let nl = desc.find("\n") ?? desc.len;
    let head = desc.sub(0, nl);
    let sp = head.find(" ") ?? head.len;
    head.sub(0, sp).parseInt().or(0)
}

// planLive is the offset of the struct's live byte (flag l<off> in
// core.fields' first line), which a row built from raw bytes must set, or -1.
fn planLive(view str desc) : int {
    let nl = desc.find("\n") ?? desc.len;
    let head = desc.sub(0, nl);
    let sp = head.find(" ") ?? head.len;
    let flags = head.sub(sp, head.len);
    let l = flags.find("l") ?? -1;
    if l < 0 { return -1; }
    flags.sub(l + 1, flags.len).parseInt().or(-1)
}

// setLive marks the row built at p a live value (see planLive).
fn setLive(*u8 p, int live) unsafe {
    if live >= 0 { mem.write(p, live, u8(1)); }
}

fn columnsOf(*Api a, *u8 st) : Shared<Columns> unsafe {
    let n = int(a[0].columnCount(st));
    var names = List<str>.withCapacity(n);
    for c in 0..n { ref names.push(cText(a[0].columnName(st, i32.wrap(c)))); }
    new Columns { names: names }
}

fn findColumn(view List<str> names, view str name) : int {
    for i in 0..names.len {
        if names[i] == name { return i; }
    }
    let low = name.toLower();
    for i in 0..names.len {
        if names[i].toLower() == low { return i; }
    }
    -1
}

// buildPlan matches T's fields (described by core.fields<T>()) with the
// statement's columns by name.
fn buildPlan(*Api a, *u8 st, view str desc, str typeName) : List<FieldPlan> ! SqlError unsafe {
    if desc == "" { return misuse("rows map onto structs, and {typeName} is not one"); }
    let lines = desc.split("\n");
    let head = lines[0].split(" ");
    let flags = head.len > 1 ? head[1] : "";
    if flags.contains("v") { return misuse("{typeName} has virtual methods; rows map onto plain structs"); }
    if flags.contains("p") { return misuse("{typeName} is packed; rows map onto plain structs"); }
    let cols = columnsOf(a, st);
    var plan = List<FieldPlan>.withCapacity(lines.len - 1);
    for li in 1..lines.len {
        let line = lines[li];
        if line == "" { continue; }
        let s1 = line.find(" ") ?? 0;
        let s2 = line.find(" ", s1 + 1) ?? line.len;
        let off = line.sub(0, s1).parseInt().or(0);
        let name = line.sub(s1 + 1, s2);
        let ty = s2 < line.len ? line.sub(s2 + 1, line.len) : "";
        let opt = ty.endsWith("?");
        let base = opt ? ty.sub(0, ty.len - 1) : ty;
        let k = kindOf(base);
        if k == null {
            return SqlError { code: MISMATCH, message: "{typeName}.{name} is {ty}; columns read into integers, f32, f64, bool, str, List<u8> and their T? forms" };
        }
        let c = findColumn(cols.names, name);
        if c < 0 && !opt {
            return SqlError { code: RANGE, message: "no column named {name} for {typeName}.{name} (columns: {cols.names.join(", ")})" };
        }
        ref plan.push(FieldPlan { name: name, off: off, kind: k, opt: opt, col: i32.wrap(c) });
    }
    plan
}

fn put<V>(*u8 p, V v) unsafe { mem.write(mem.cast<V>(p), 0, mem.take(v)); }

fn putOpt<V>(*u8 p, V v) unsafe {
    var V? o = mem.take(v);
    mem.write(mem.cast<V?>(p), 0, mem.take(o));
}

fn typeError(*Api a, *u8 st, view FieldPlan f, i32 ty, str want) : SqlError unsafe {
    SqlError { code: MISMATCH, message: "column {cText(a[0].columnName(st, f.col))} is {storageName(ty)}, not {want}, for field {f.name}" }
}

fn storageName(i32 ty) : str {
    if ty == T_INTEGER { return "INTEGER"; }
    if ty == T_FLOAT { return "REAL"; }
    if ty == T_TEXT { return "TEXT"; }
    if ty == T_BLOB { return "BLOB"; }
    "NULL"
}

fn textOf(*Api a, *u8 st, i32 c) : str unsafe {
    let p = a[0].columnText(st, c);
    let n = int(a[0].columnBytes(st, c));
    if mem.isNull(p) || n == 0 { return ""; }
    core.strFromBytes(p, n)
}

fn blobOf(*Api a, *u8 st, i32 c) : List<u8> unsafe {
    let p = a[0].columnBlob(st, c);
    let n = int(a[0].columnBytes(st, c));
    if mem.isNull(p) || n == 0 { return List<u8>(); }
    let d = mem.alloc<u8>(n);
    mem.copy(d, p, n);
    List<u8>.fromRaw(d, n, n)
}

// putInt stores v into an integer field of kind k, or returns false when
// it does not fit.
fn putInt(*u8 p, Kind k, bool opt, int v) : bool unsafe {
    match k {
        I64 => { if opt { putOpt<i64>(p, v); } else { put<i64>(p, v); } },
        I32 => {
            if v < -2147483648 || v > 2147483647 { return false; }
            if opt { putOpt<i32>(p, i32.wrap(v)); } else { put<i32>(p, i32.wrap(v)); }
        },
        I16 => {
            if v < -32768 || v > 32767 { return false; }
            if opt { putOpt<i16>(p, i16.wrap(v)); } else { put<i16>(p, i16.wrap(v)); }
        },
        I8 => {
            if v < -128 || v > 127 { return false; }
            if opt { putOpt<i8>(p, i8.wrap(v)); } else { put<i8>(p, i8.wrap(v)); }
        },
        U8 => {
            if v < 0 || v > 255 { return false; }
            if opt { putOpt<u8>(p, u8.wrap(v)); } else { put<u8>(p, u8.wrap(v)); }
        },
        U16 => {
            if v < 0 || v > 65535 { return false; }
            if opt { putOpt<u16>(p, u16.wrap(v)); } else { put<u16>(p, u16.wrap(v)); }
        },
        U32 => {
            if v < 0 || v > 4294967295 { return false; }
            if opt { putOpt<u32>(p, u32.wrap(v)); } else { put<u32>(p, u32.wrap(v)); }
        },
        U64 => { if opt { putOpt<u64>(p, u64.wrap(v)); } else { put<u64>(p, u64.wrap(v)); } },
        Bool => { if opt { putOpt<bool>(p, v != 0); } else { put<bool>(p, v != 0); } },
        _ => { return false; },
    }
    true
}

// fillField reads the plan's column of the current row into its field.
fn fillField(*Api a, *u8 st, *u8 base, view FieldPlan f) : void ! SqlError unsafe {
    if f.col < 0 { return; }
    let ty = a[0].columnType(st, f.col);
    if ty == T_NULL {
        if f.opt { return; }
        return SqlError { code: MISMATCH, message: "column {cText(a[0].columnName(st, f.col))} is NULL, but field {f.name} is not nullable" };
    }
    let p = mem.offset(base, f.off);
    match f.kind {
        Text => {
            if ty != T_TEXT { return typeError(a, st, f, ty, "TEXT"); }
            let s = textOf(a, st, f.col);
            if f.opt { putOpt<str>(p, s); } else { put<str>(p, s); }
        },
        Bytes => {
            if ty != T_BLOB && ty != T_TEXT { return typeError(a, st, f, ty, "BLOB"); }
            let l = blobOf(a, st, f.col);
            if f.opt { putOpt<List<u8>>(p, l); } else { put<List<u8>>(p, l); }
        },
        F64 => {
            if ty != T_FLOAT && ty != T_INTEGER { return typeError(a, st, f, ty, "REAL"); }
            let x = a[0].columnDouble(st, f.col);
            if f.opt { putOpt<f64>(p, x); } else { put<f64>(p, x); }
        },
        F32 => {
            if ty != T_FLOAT && ty != T_INTEGER { return typeError(a, st, f, ty, "REAL"); }
            let x = f32(a[0].columnDouble(st, f.col));
            if f.opt { putOpt<f32>(p, x); } else { put<f32>(p, x); }
        },
        _ => {
            if ty != T_INTEGER { return typeError(a, st, f, ty, "INTEGER"); }
            let v = int(a[0].columnInt(st, f.col));
            if !putInt(p, f.kind, f.opt, v) {
                return SqlError { code: MISMATCH, message: "column {cText(a[0].columnName(st, f.col))} holds {v}, which does not fit field {f.name}" };
            }
        },
    }
}

// readAll steps st to the end, building each row as a T in a zeroed
// scratch value (fields with no column stay null) and moving it out.
fn readAll<T>(*Api a, *u8 db, *u8 st, view List<FieldPlan> plan, int size, int live, ref List<T> out) : void ! SqlError unsafe {
    let n = size > 0 ? size : 1;
    let scratch = mem.allocZeroed<u8>(n);
    defer mem.free(scratch);
    loop {
        let rc = a[0].step(st);
        if rc == SQLITE_DONE { return; }
        if rc != SQLITE_ROW { return dbError(a, db); }
        var i = 0;
        while i < plan.len {
            match fillField(a, st, scratch, plan[i]) {
                Ok(v) => {},
                Err(e) => {
                    mem.drop(mem.cast<T>(scratch), 0);
                    return e;
                },
            }
            i += 1;
        }
        setLive(scratch, live);
        ref out.push(mem.read(mem.cast<T>(scratch), 0));
        mem.zero(scratch, n);
    }
}

// ---------------------------------------------------------------- untyped rows

// Columns is the column names of a result, shared by its rows.
struct Columns {
    List<str> names;
}

// Row is one row of a result, read by column index (from 0) or name.
struct Row {
    priv Shared<Columns> cols;
    priv List<Value> vals;
}

fn valueOf(*Api a, *u8 st, i32 c) : Value unsafe {
    let ty = a[0].columnType(st, c);
    if ty == T_INTEGER { return Value.Int(int(a[0].columnInt(st, c))); }
    if ty == T_FLOAT { return Value.Real(a[0].columnDouble(st, c)); }
    if ty == T_TEXT { return Value.Text(textOf(a, st, c)); }
    if ty == T_BLOB { return Value.Blob(blobOf(a, st, c)); }
    Value.Null
}

fn readRow(*Api a, *u8 st, view Shared<Columns> cols) : Row unsafe {
    let n = cols.names.len;
    var vals = List<Value>.withCapacity(n);
    for c in 0..n { ref vals.push(valueOf(a, st, i32.wrap(c))); }
    Row { cols: cols, vals: vals }
}

fn wrongType(view Row r, int i, str want) : SqlError {
    SqlError { code: MISMATCH, message: "column {r.name(i)} is {r.vals[i].typeName()}, not {want}" }
}

impl Row {
    // len is the number of columns.
    fn len(view self) : int { self.vals.len }

    // columns lists the column names, in order.
    fn columns(view self) : List<str> { self.cols.names }

    // name is column i's name ("" when out of range).
    fn name(view self, int i) : str { i >= 0 && i < self.cols.names.len ? self.cols.names[i] : "" }

    // index is the position of the named column (exact, else ignoring ASCII case).
    fn index(view self, str name) : int ! SqlError {
        let i = findColumn(self.cols.names, name);
        if i < 0 { return SqlError { code: RANGE, message: "no column named {name} (columns: {self.cols.names.join(", ")})" }; }
        i
    }

    priv fn at(view self, int i) : int ! SqlError {
        if i < 0 || i >= self.vals.len { return SqlError { code: RANGE, message: "no column {i} (the row has {self.vals.len})" }; }
        i
    }

    fn value(view self, int i) : Value ! SqlError { self.vals[self.at(i)?] }
    fn value(view self, str name) : Value ! SqlError { self.vals[self.index(name)?] }

    fn isNull(view self, int i) : bool ! SqlError { self.vals[self.at(i)?].isNull() }
    fn isNull(view self, str name) : bool ! SqlError { self.vals[self.index(name)?].isNull() }

    // intOrNull reads an INTEGER column, null for NULL. The other
    // ...OrNull reads are alike; the plain ones refuse NULL.
    fn intOrNull(view self, int i) : int? ! SqlError {
        let c = self.at(i)?;
        var int? out = null;
        match self.vals[c] {
            Null => {},
            Int(v) => { out = v; },
            _ => { return wrongType(self, c, "INTEGER"); },
        }
        out
    }

    // f64OrNull reads a REAL or INTEGER column.
    fn f64OrNull(view self, int i) : f64? ! SqlError {
        let c = self.at(i)?;
        var f64? out = null;
        match self.vals[c] {
            Null => {},
            Int(v) => { out = f64(v); },
            Real(v) => { out = v; },
            _ => { return wrongType(self, c, "REAL"); },
        }
        out
    }

    fn strOrNull(view self, int i) : str? ! SqlError {
        let c = self.at(i)?;
        var str? out = null;
        match self.vals[c] {
            Null => {},
            Text(v) => { out = v; },
            _ => { return wrongType(self, c, "TEXT"); },
        }
        out
    }

    // blobOrNull reads a BLOB column, or a TEXT one's bytes.
    fn blobOrNull(view self, int i) : List<u8>? ! SqlError {
        let c = self.at(i)?;
        var List<u8>? out = null;
        match self.vals[c] {
            Null => {},
            Blob(v) => { out = v; },
            Text(v) => { out = v.bytes(); },
            _ => { return wrongType(self, c, "BLOB"); },
        }
        out
    }

    // boolOrNull reads an INTEGER column as v != 0.
    fn boolOrNull(view self, int i) : bool? ! SqlError {
        let c = self.at(i)?;
        var bool? out = null;
        match self.vals[c] {
            Null => {},
            Int(v) => { out = v != 0; },
            _ => { return wrongType(self, c, "INTEGER"); },
        }
        out
    }

    fn intOrNull(view self, str name) : int? ! SqlError { self.intOrNull(self.index(name)?) }
    fn f64OrNull(view self, str name) : f64? ! SqlError { self.f64OrNull(self.index(name)?) }
    fn strOrNull(view self, str name) : str? ! SqlError { self.strOrNull(self.index(name)?) }
    fn blobOrNull(view self, str name) : List<u8>? ! SqlError { self.blobOrNull(self.index(name)?) }
    fn boolOrNull(view self, str name) : bool? ! SqlError { self.boolOrNull(self.index(name)?) }

    priv fn notNull(view self, int i) : SqlError { SqlError { code: MISMATCH, message: "column {self.name(i)} is NULL" } }

    fn int(view self, int i) : int ! SqlError {
        let v = self.intOrNull(i)?;
        if v == null { return self.notNull(i); }
        v
    }

    fn f64(view self, int i) : f64 ! SqlError {
        let v = self.f64OrNull(i)?;
        if v == null { return self.notNull(i); }
        v
    }

    fn str(view self, int i) : str ! SqlError {
        let v = self.strOrNull(i)?;
        if v == null { return self.notNull(i); }
        v
    }

    fn blob(view self, int i) : List<u8> ! SqlError {
        let v = self.blobOrNull(i)?;
        if v == null { return self.notNull(i); }
        v
    }

    fn bool(view self, int i) : bool ! SqlError {
        let v = self.boolOrNull(i)?;
        if v == null { return self.notNull(i); }
        v
    }

    fn int(view self, str name) : int ! SqlError { self.int(self.index(name)?) }
    fn f64(view self, str name) : f64 ! SqlError { self.f64(self.index(name)?) }
    fn str(view self, str name) : str ! SqlError { self.str(self.index(name)?) }
    fn blob(view self, str name) : List<u8> ! SqlError { self.blob(self.index(name)?) }
    fn bool(view self, str name) : bool ! SqlError { self.bool(self.index(name)?) }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.write("{{");
        for i in 0..self.vals.len {
            if i > 0 { ref b.write(", "); }
            ref b.write("{self.name(i)}: {self.vals[i].sql()}");
        }
        ref b.write("}}");
    }
}

// ---------------------------------------------------------------- statements

struct StmtBox {
    int rc;
    Db db;
    *u8 st;
    str sql;
    Shared<Columns>? cols;
    str planDesc;
    List<FieldPlan> plan;
    int planSize;
}

// Stmt is a prepared statement from Db.prepare, bound and stepped by hand.
// Copies share it; it is finalized when the last one goes away.
struct Stmt {
    priv *StmtBox b;
}

impl Stmt {
    // bind sets parameter i (from 1) to v, which put takes.
    fn bind<V>(view self, int i, V v) : void ! SqlError unsafe {
        let a = api()?;
        var bd = Binder { a: a, st: self.b[0].st, i: i32.wrap(i - 1), rc: 0, copy: true };
        ref bd.put(v);
        bd.check()
    }

    // reset rewinds the statement and clears its parameters.
    fn reset(view self) unsafe {
        match api() {
            Ok(a) => {
                a[0].reset(self.b[0].st);
                a[0].clearBindings(self.b[0].st);
            },
            Err(e) => {},
        }
    }

    // step runs to the next row: true when there is one to read with row()
    // or get<T>(), false once done.
    fn step(view self) : bool ! SqlError unsafe {
        let (a, db) = self.b[0].db.live()?;
        let rc = a[0].step(self.b[0].st);
        if rc == SQLITE_ROW { return true; }
        if rc == SQLITE_DONE { return false; }
        dbError(a, db)
    }

    priv fn cols(view self, *Api a) : Shared<Columns> unsafe {
        let have = self.b[0].cols;
        if have != null { return have; }
        let c = columnsOf(a, self.b[0].st);
        self.b[0].cols = c;
        c
    }

    // row is the current row.
    fn row(view self) : Row ! SqlError unsafe {
        let a = api()?;
        readRow(a, self.b[0].st, self.cols(a))
    }

    priv fn planFor<T>(view self, *Api a) : void ! SqlError unsafe {
        let desc = core.fields<T>();
        if self.b[0].planDesc != desc || desc == "" {
            self.b[0].plan = buildPlan(a, self.b[0].st, desc, core.typeName<T>())?;
            self.b[0].planDesc = desc;
            self.b[0].planSize = planSize(desc);
        }
    }

    // get reads the current row into a T, by column name.
    fn get<T>(view self) : T ! SqlError unsafe {
        let a = api()?;
        self.planFor<T>(a)?;
        let n = self.b[0].planSize > 0 ? self.b[0].planSize : 1;
        let scratch = mem.allocZeroed<u8>(n);
        defer mem.free(scratch);
        var i = 0;
        while i < self.b[0].plan.len {
            match fillField(a, self.b[0].st, scratch, self.b[0].plan[i]) {
                Ok(v) => {},
                Err(e) => {
                    mem.drop(mem.cast<T>(scratch), 0);
                    return e;
                },
            }
            i += 1;
        }
        setLive(scratch, planLive(self.b[0].planDesc));
        mem.read(mem.cast<T>(scratch), 0)
    }

    // exec runs the statement to the end and resets it (keeping its
    // parameters), returning the rows it changed.
    fn exec(view self) : int ! SqlError unsafe {
        let (a, db) = self.b[0].db.live()?;
        let r = runToEnd(a, db, self.b[0].st);
        a[0].reset(self.b[0].st);
        r?;
        int(a[0].changes(db))
    }

    // query reads every remaining row into a T, then resets.
    fn query<T>(view self) : List<T> ! SqlError unsafe {
        let (a, db) = self.b[0].db.live()?;
        self.planFor<T>(a)?;
        var out = List<T>();
        let r = readAll<T>(a, db, self.b[0].st, self.b[0].plan, self.b[0].planSize, planLive(self.b[0].planDesc), ref out);
        a[0].reset(self.b[0].st);
        r?;
        out
    }

    // rows reads every remaining row, then resets.
    fn rows(view self) : List<Row> ! SqlError unsafe {
        let (a, db) = self.b[0].db.live()?;
        let cols = self.cols(a);
        var out = List<Row>();
        loop {
            let rc = a[0].step(self.b[0].st);
            if rc == SQLITE_DONE { break; }
            if rc != SQLITE_ROW {
                let e = dbError(a, db);
                a[0].reset(self.b[0].st);
                return e;
            }
            ref out.push(readRow(a, self.b[0].st, cols));
        }
        a[0].reset(self.b[0].st);
        out
    }

    fn sql(view self) : str unsafe { self.b[0].sql }

    fn clone(view self) : Stmt unsafe {
        core.atomicAdd(mem.addr(self.b[0].rc), 1);
        Stmt { b: self.b }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.b[0].rc), -1) == 1 {
            match api() {
                Ok(a) => a[0].finalize(self.b[0].st),
                Err(e) => 0,
            };
            mem.drop(self.b, 0);
            mem.free(self.b);
        }
    }
}

// ---------------------------------------------------------------- transactions

struct TxBox {
    int rc;
    Db db;
    int depth;    // 0: BEGIN ... COMMIT; n: SAVEPOINT bismuth_n
    bool done;
}

// Tx is an open transaction from Db.begin. Copies share it; when the last
// one goes away before commit() or rollback(), it rolls back, so an error
// passed up with ? undoes the work:
//
//   let tx = db.begin()?;
//   db.exec("update ...")?;      // an error here rolls back
//   tx.commit()?;
struct Tx {
    priv *TxBox b;
}

impl Tx {
    priv fn innermost(view self) : void ! SqlError unsafe {
        if self.b[0].done { return misuse("the transaction has already ended"); }
        if self.b[0].db.b[0].txDepth != self.b[0].depth + 1 {
            return misuse("a transaction inside this one is still open");
        }
    }

    // commit makes the transaction's changes permanent (or folds a
    // savepoint into the transaction around it).
    fn commit(view self) : void ! SqlError unsafe {
        self.innermost()?;
        let d = self.b[0].depth;
        if d == 0 {
            self.b[0].db.exec("COMMIT")?;
        } else {
            self.b[0].db.exec("RELEASE bismuth_{d}")?;
        }
        self.b[0].done = true;
        self.b[0].db.b[0].txDepth = d;
    }

    // rollback undoes the transaction's changes.
    fn rollback(view self) : void ! SqlError unsafe {
        self.innermost()?;
        let d = self.b[0].depth;
        self.b[0].done = true;
        self.b[0].db.b[0].txDepth = d;
        if d == 0 {
            self.b[0].db.exec("ROLLBACK")?;
        } else {
            self.b[0].db.exec("ROLLBACK TO bismuth_{d}")?;
            self.b[0].db.exec("RELEASE bismuth_{d}")?;
        }
    }

    fn isDone(view self) : bool unsafe { self.b[0].done }

    fn clone(view self) : Tx unsafe {
        core.atomicAdd(mem.addr(self.b[0].rc), 1);
        Tx { b: self.b }
    }

    fn drop(ref self) unsafe {
        if core.atomicAdd(mem.addr(self.b[0].rc), -1) == 1 {
            if !self.b[0].done && self.b[0].db.isOpen() {
                // inner transactions left open end with this one
                let d = self.b[0].depth;
                if self.b[0].db.b[0].txDepth > d + 1 { self.b[0].db.b[0].txDepth = d + 1; }
                match self.rollback() {
                    Ok(v) => {},
                    Err(e) => {},
                }
            }
            mem.drop(self.b, 0);
            mem.free(self.b);
        }
    }
}
