// List.truncate and StrBuf.truncate panic on a negative length instead
// of corrupting the heap (#158); other lengths keep a prefix.
async fn truncList(int n) : int {
    catchPanics();
    var xs = List<str>();
    for i in 0..4 { ref xs.push("item {i}"); }
    ref xs.truncate(n);
    xs.len()
}

async fn truncBuf(int n) : int {
    catchPanics();
    var b = StrBuf.new();
    ref b.write("hello");
    ref b.truncate(n);
    b.len()
}

fn main() {
    for n in [2, 9, 0, -1] {
        let t = spawn truncList(n);
        t.wait();
        match t.panicked() {
            null => print("List.truncate({n}): len {await t}"),
            msg => print("List.truncate({n}) panicked: {msg}"),
        }
    }
    for n in [3, 9, 0, -2] {
        let t = spawn truncBuf(n);
        t.wait();
        match t.panicked() {
            null => print("StrBuf.truncate({n}): len {await t}"),
            msg => print("StrBuf.truncate({n}) panicked: {msg}"),
        }
    }
    var b = StrBuf.new();
    ref b.write("hello");
    ref b.truncate(4);
    print(b.str());
}
