// The scheduler sizes the descriptor table before it starts its threads
// (#579): once threads share the table, each growth makes every thread
// opening a descriptor wait out an RCU grace period, which the monitor
// takes for blocked workers. The table holds 1024 descriptors (or the
// soft limit's worth, when that is lower) once a task has run.

import std.io.fs;

fn field(str text, str name) : int {
    for line in text.lines() {
        if line.startsWith(name) {
            let parts = line.sub(name.len(), line.len()).trim().split(" ");
            return parts[0].parseInt().or(-1);
        }
    }
    -1
}

fn answer() : int { 42 }

fn main() {
    let t = spawn answer();
    let v = await t;
    let status = fs.readText("/proc/self/status").expect("read /proc/self/status");
    let size = field(status, "FDSize:");
    let limits = fs.readText("/proc/self/limits").expect("read /proc/self/limits");
    let soft = field(limits, "Max open files");
    let want = soft > 0 && soft < 1024 ? soft : 1024;
    assert(size >= want, "FDSize {size}, want at least {want} (soft limit {soft})");
    print("task {v}, descriptor table sized: ok");
}
