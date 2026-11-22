// A lambda capturing a local also escapes when it is returned inside an
// enum variant, through a helper whose result can hold it, or in a
// spawned task.
// error: 19:52: error: this lambda captures local by reference and is returned
// error: 21:44: error: this lambda captures local by reference and is returned
// error: 25:5: error: this lambda captures local by reference and is returned
// error: 31:67: error: this lambda captures local by reference and is returned
enum Holder { H(fn() : int f) }
struct Box { fn() : int f; }

fn wrap(fn() : int f) : Box { Box { f: f } }
fn run(fn() : int f) : int { f() }
fn count(List<int> xs, fn(int) : bool p) : int {
    var k = 0;
    for x in xs { if p(x) { k += 1; } }
    k
}

fn mkHolder(int n) : Holder { var local = n; Holder.H(() => local + 1) }

fn mkBox(int n) : Box { var local = n; wrap(() => local + 1) }

fn mkTask() : Task<int> {
    var local = 41;
    spawn run(() => {
        local += 1;
        local
    })
}

fn mkNamed(int n) : Box { var local = n; let f = () => local; wrap(f) }

// fine: the results cannot hold the lambda, or it captures nothing
fn above(List<int> xs, int n) : int { count(xs, x => x > n) }
fn now(int n) : int { var local = n; run(() => local * 2) }
fn plain() : Box { wrap(() => 7) }

fn main() {
    print("{above([1, 2, 3], 1)} {now(2)} {plain().f()}");
}
