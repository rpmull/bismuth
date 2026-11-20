// What tasks may share (see tests/errors/task_shared_handle.bi for what they
// may not): a Shared object they only read, Shared objects they create and write
// themselves, and Mutex, Atomic and Chan handles.
struct Score { int points; }

struct Config {
    str name;
    int step;
}

fn total(Shared<Config> c, int n) : int {
    var t = 0;
    for i in 0..n { t += c.step; }
    t
}

fn ownWork(int n) : int {
    var s = new Score { points: 0 };       // the task's own object
    for i in 0..n { s.points += 1; }
    s.points
}

fn bumpMany(Mutex<Score> s, int n) {
    for i in 0..n { s.lock(sc => { sc.points += 1; }); }
}

fn mixed(Shared<Config> c, Mutex<Score> m, int n) {
    for i in 0..n { m.lock(sc => { sc.points += c.step; }); }
}

fn count(Atomic<int> hits, int n) { for i in 0..n { hits.add(1); } }

fn produce(Chan<int> ch, int n) {
    for i in 1..=n { ch.send(i); }
    ch.close();
}

fn main() {
    let cfg = new Config { name: "fast", step: 3 };
    let a = spawn total(cfg, 10);
    let b = spawn total(cfg, 20);
    print("read-only Shared object: {await a} {await b} ({cfg.name})");

    let o1 = spawn ownWork(1000);
    let o2 = spawn ownWork(2000);
    print("own objects: {await o1} {await o2}");

    let score = Mutex<Score>(Score { points: 0 });
    let m1 = spawn bumpMany(score, 20_000);
    let m2 = spawn bumpMany(score, 20_000);
    await m1;
    await m2;
    print("mutex: {score.get().points}");
    let x1 = spawn mixed(cfg, score, 100);
    let x2 = spawn mixed(cfg, score, 100);
    await x1;
    await x2;
    print("mutex and a read-only Shared object: {score.get().points}");

    let hits = Atomic<int>(0);
    let h1 = spawn count(hits, 10_000);
    let h2 = spawn count(hits, 10_000);
    await h1;
    await h2;
    print("atomic: {hits.load()}");

    let ch = Chan<int>(4);
    let p = spawn produce(ch, 5);
    var sum = 0;
    for x in ch { sum += x; }
    await p;
    print("chan: {sum}");

    var reads = Atomic<int>(0);
    parallel for i in 0..100 {
        reads.add(cfg.step);
    }
    print("parallel read: {reads.load()}");
}
