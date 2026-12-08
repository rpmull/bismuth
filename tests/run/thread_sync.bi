// Threads (startThread) sharing an Atomic, a Mutex and channels with the
// program's first thread and each other, through a static cell: on the
// web, Workers on a shared memory (#796).

struct Shared {
    Atomic<int> hits;
    Mutex<int> total;
    Chan<int> results;
    Chan<int> jobs;
    Chan<int> answers;
}

fn shared() : *Shared unsafe { core.static<Shared>("ts.shared") }
fn nextId() : int unsafe { core.atomicAdd(core.static<int>("ts.id"), 1) }

fn counter() unsafe {
    let s = shared();
    let id = nextId();
    for i in 0..2000 {
        s[0].hits.add(1);
        s[0].total.lock(v => { v += i % 3; });
    }
    s[0].results.send(id);
}

fn squarer() unsafe {
    let s = shared();
    for x in s[0].jobs { s[0].answers.send(x * x); }
    s[0].answers.close();
}

fn main() {
    unsafe {
        mem.write(shared(), 0, Shared {
            hits: Atomic<int>(0), total: Mutex<int>(0), results: Chan<int>(8), jobs: Chan<int>(2), answers: Chan<int>(2),
        });
        let s = shared();
        for k in 0..3 { startThread(counter); }
        var ids = 0;
        for k in 0..3 { ids += s[0].results.recv() ?? -100; }
        print("ids {ids} hits {s[0].hits.load()} total {s[0].total.get()}");

        // a thread waits on a channel the first thread feeds
        startThread(squarer);
        for x in 1..=5 { s[0].jobs.send(x); }
        s[0].jobs.close();
        var sq = 0;
        for y in s[0].answers { sq += y; }
        print("squares {sq}");
    }
}
