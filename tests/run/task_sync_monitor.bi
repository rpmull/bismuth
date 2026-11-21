// TaskSync: a lock and condition whose waits park tasks.
struct Box {
    TaskSync s;
    int items;
    int taken;
}

async fn consumer(*Box b, int n) unsafe {
    var i = 0;
    while i < n {
        taskSyncLock(b[0].s);
        while b[0].items == 0 { taskSyncWaitFor(b[0].s, 50000000); }
        b[0].items -= 1;
        b[0].taken += 1;
        taskSyncUnlock(b[0].s);
        i += 1;
    }
}

fn main() unsafe {
    let b = mem.alloc<Box>(1);
    mem.write(b, 0, Box { s: taskSyncNew(), items: 0, taken: 0 });
    var ts = List<Task<void>>();
    // more waiting tasks than threads: a blocking condition would stall
    for k in 0..200 { ref ts.push(spawn consumer(b, 50)); }
    var i = 0;
    while i < 10000 {
        taskSyncLock(b[0].s);
        b[0].items += 1;
        taskSyncNotify(b[0].s);
        taskSyncUnlock(b[0].s);
        i += 1;
    }
    for t in ts { await t; }
    print("taken {b[0].taken}, left {b[0].items}");
    taskSyncFree(b[0].s);
}
