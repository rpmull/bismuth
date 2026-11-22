// A struct that defines opCmp satisfies T: Ord, as < and > on it work.
struct Ver {
    int major;
    int minor;

    fn opCmp(self, Ver o) : int { self.major != o.major ? self.major - o.major : self.minor - o.minor }
}

struct Pair<T> {
    T a;
    T b;
}

fn largest<T: Ord>(T a, T b) : T { a > b ? a : b }

fn ordered<T: Ord>(Pair<T> p) : bool { p.a <= p.b }

fn main() {
    let x = Ver { major: 1, minor: 4 };
    let y = Ver { major: 1, minor: 10 };
    print("{largest(x, y)} {largest(3, 2)} {largest("fig", "pear")} {largest('a', 'b')}");
    print("{ordered(Pair<Ver> { a: x, b: y })} {ordered(Pair<Ver> { a: y, b: x })}");
    let List<Ver> vs = [y, x, Ver { major: 0, minor: 99 }];
    print("{vs.sortBy((a, b) => a < b)}");
}
