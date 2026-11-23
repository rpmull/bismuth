// A shared library (bic build --library -I sdk), loaded at run time by
// host.bi (TestLibrary). Its runtime is its own: strings, lists and
// interpolation work in it as in a program.
import util.greet;

struct Counter {
    int n = 0;
}

fn bump(ref Counter c) { c.n += 1; }

@cname("add_twice")
export c fn addTwice(i64 a, i64 b) : i64 {
    var c = Counter {};
    bump(ref c);
    bump(ref c);
    let List<int> xs = [int(a), int(b)];
    if greet.greeting("{xs.sum()}") != "hello, {a + b}" { return -1; }
    (a + b) * i64(c.n)
}
