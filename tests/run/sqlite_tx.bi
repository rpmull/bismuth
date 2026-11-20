// std.db.sqlite: transactions that roll back unless committed (also when
// an error leaves through ?), savepoints inside them, prepared statements
// stepped by hand, and a database file opened again read-only.
import std.db.sqlite;
import std.io.fs;

struct Account {
    str name;
    int balance;
}

fn balances(sqlite.Db db) : str ! sqlite.SqlError {
    let rows = db.query<Account>("select name, balance from accounts order by name")?;
    rows.map(a => "{a.name}={a.balance}").join(" ")
}

// transfer moves money in a transaction; the check fails after the
// first update, and the ? drops the Tx, which rolls the update back.
fn transfer(sqlite.Db db, str from, str to, int amount) : void ! sqlite.SqlError {
    let tx = db.begin()?;
    db.exec("update accounts set balance = balance - ? where name = ?", amount, from)?;
    db.exec("update accounts set balance = balance + ? where name = ?", amount, to)?;
    let left = db.rows("select balance from accounts where name = ?", from)?;
    if left[0].int(0)? < 0 {
        return sqlite.SqlError { code: sqlite.CONSTRAINT, message: "{from} cannot pay {amount}" };
    }
    tx.commit()
}

fn transactions(sqlite.Db db) : void ! sqlite.SqlError {
    db.exec("create table accounts (name text primary key, balance int not null)")?;
    db.exec("insert into accounts values ('ann', 100), ('bob', 50)")?;
    print("start: {balances(db)?}");

    transfer(db, "ann", "bob", 30)?;
    print("after 30: {balances(db)?} in tx {db.inTransaction()}");

    match transfer(db, "bob", "ann", 500) {
        Ok(v) => print("??"),
        Err(e) => print("refused: {e.message}"),
    }
    print("after 500: {balances(db)?} in tx {db.inTransaction()}");

    {
        let tx = db.begin()?;
        db.exec("delete from accounts")?;
        print("inside: {balances(db)?}");
        tx.rollback()?;
    }
    print("rolled back: {balances(db)?}");

    {
        let tx = db.begin()?;
        db.exec("insert into accounts values (?, ?)", "cy", 5)?;
        // a forgotten commit: the drop at the end of the block rolls back
    }
    print("dropped: {balances(db)?} in tx {db.inTransaction()}");

    // savepoints: the inner one rolls back, the outer one commits
    let outer = db.begin()?;
    db.exec("insert into accounts values (?, ?)", "dee", 1)?;
    let inner = db.begin()?;
    db.exec("insert into accounts values (?, ?)", "eve", 2)?;
    match outer.commit() {
        Ok(v) => print("??"),
        Err(e) => print("outer first: {e.message}"),
    }
    inner.rollback()?;
    let again = db.begin()?;
    db.exec("update accounts set balance = 9 where name = ?", "dee")?;
    again.commit()?;
    outer.commit()?;
    print("savepoints: {balances(db)?} in tx {db.inTransaction()}");
    match outer.commit() {
        Ok(v) => print("??"),
        Err(e) => print("twice: {e.code} {e.message}"),
    }
}

fn statements(sqlite.Db db) : void ! sqlite.SqlError {
    let ins = db.prepare("insert into accounts values (?, ?)")?;
    for i in 0..3 {
        ins.bind(1, "auto{i}")?;
        ins.bind(2, i * 10)?;
        ins.exec()?;
    }
    let q = db.prepare("select name, balance from accounts where balance >= ? order by balance desc, name")?;
    q.bind(1, 10)?;
    var n = 0;
    while q.step()? {
        let a = q.get<Account>()?;
        let r = q.row()?;
        print("  {a.name} {a.balance} {r.str(0)?}");
        n += 1;
    }
    q.reset();
    q.bind(1, 60)?;
    let rich = q.query<Account>()?;
    print("stepped {n}, rich {rich.map(a => a.name).join(",")}, sql {q.sql()}");
    let more = q.rows()?;
    print("rows again {more.len}");
    match q.bind(3, 1) {
        Ok(v) => print("??"),
        Err(e) => print("bind 3: {e.code}"),
    }
    match db.prepare("select 1; select 2") {
        Ok(s) => print("??"),
        Err(e) => print("two statements: {e.code}"),
    }
}

fn files() : void ! sqlite.SqlError {
    let path = "bismuth_sqlite_test.db";
    fs.remove(path).or(());
    {
        let db = sqlite.open(path)?;
        db.exec("create table kv (k text primary key, v blob)")?;
        let List<u8> bytes = [0, 1, 2, 3, 255];
        db.exec("insert into kv values (?, ?)", "bytes", bytes)?;
        db.exec("insert into kv values (?, ?)", "text", "hello")?;
    }
    {
        let db = sqlite.open(path, { readOnly: true })?;
        for r in db.rows("select k, v from kv order by k")? {
            print("  {r.str("k")?}: {r.blob("v")?} {r}");
        }
        match db.exec("insert into kv values ('x', null)") {
            Ok(n) => print("??"),
            Err(e) => print("read-only: {e.primary() == sqlite.READONLY} {e.message}"),
        }
    }
    match sqlite.open("no_such_dir/x.db") {
        Ok(db) => print("??"),
        Err(e) => print("missing dir: {e.code}"),
    }
    match sqlite.open("{path}-none", { create: false }) {
        Ok(db) => print("??"),
        Err(e) => print("no create: {e.code}"),
    }
    fs.remove(path).or(());
    print("file removed {!fs.exists(path)}");
}

fn main() : void ! sqlite.SqlError {
    let db = sqlite.open(":memory:")?;
    transactions(db)?;
    statements(db)?;
    files()?;
}
