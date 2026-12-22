// The first read of the environment from several threads at once: a child's
// tasks each read a variable as the first thing they do, and each has to
// see it. The parent starts itself CHILDREN times, since a process has only
// one first read. Runs on Linux and macOS too; on OSMX build it with
// --target osmx and run it in a guest with more than one processor. Prints
// ENVRACE PASS at the end.
import std.os;
import std.os.process;

const CHILDREN = 100;
const TASKS = 4;
const NAME = "ENVRACE_VALUE";

fn see(Atomic<int> here) : bool {
    here.add(1);
    while here.load() < TASKS { yieldNow(); }
    (os.env(NAME) ?? "") == "here"
}

fn child() : int {
    let here = Atomic<int>(0);
    var List<Task<bool>> ts = [];
    for _ in 0..TASKS { ref ts.push(spawn see(here)); }
    var missed = 0;
    for t in ts { if !(await t) { missed += 1; } }
    missed
}

fn main() {
    let args = os.args();
    if args.len() > 1 { os.exit(child()); }
    var o = process.Options {};
    ref o.setEnv(NAME, "here");
    var bad = 0;
    for _ in 0..CHILDREN {
        match process.run([args[0], "child"], o) {
            Ok(r) => { if !r.status.success() { bad += 1; } },
            Err(e) => { print("start: {e}"); os.exit(1); },
        }
    }
    print("{bad} of {CHILDREN} children missed the variable");
    print(bad == 0 ? "ENVRACE PASS" : "ENVRACE FAIL");
    os.exit(bad == 0 ? 0 : 1);
}
