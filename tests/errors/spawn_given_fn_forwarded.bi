// error: 9:70: error: spawn task: the task calls a function value (in task, spawn_given_fn_forwarded.bi:7)
// a function value the task was given, passed to a function that calls
// it, is still a call of a function value
struct File { int t; }
struct Store { Shared<File> f; List<fn(str)> ws; }
fn run(fn(str) f) { f("y"); }
fn task(Store s) { run(s.ws[0]); }

fn main() { let st = Store { f: new File { t: 0 }, ws: [] }; let k = spawn task(st); k.wait(); }
