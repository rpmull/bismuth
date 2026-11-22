// a task given a function-typed field it never calls may run a lambda it
// wrote itself through a function that calls its parameter (#338)
struct File { int t; }
struct Tree { Map<str, Shared<File>> files = Map<str, Shared<File>>(); int head = 0; }
struct Store { Mutex<Tree> st; List<fn(str)> ws; }

fn twice(fn() f) { f(); f(); }

fn task(Store s) {
    s.st.lock(t => { t.head += 1; });
    twice(() => { s.st.lock(t => { t.head += 10; }); });
}

fn main() {
    let st = Store { st: Mutex<Tree>.new(Tree {}), ws: [] };
    let k = spawn task(st);
    k.wait();
    print("{st.st.get().head}");
}
