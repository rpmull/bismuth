// Indexes that are expressions of untyped constants (#107), on fixed
// arrays and raw pointers as on lists.
const N = 10;
const K = 3;

fn main() {
    var [4]int a;
    a[N - 9] = 5;
    a[K] = a[N - 9] + K;
    a[(N - K) / 7 - 1] = 2;
    print("{a[0]} {a[N - 9]} {a[K]}");
    unsafe {
        let p = mem.cast<int>(mem.addr(a));
        print("{p[N - 7]} {p[K - 2]}");
    }
    let List<int> xs = [4, 5, 6];
    print("{xs[N - 8]}");
}
