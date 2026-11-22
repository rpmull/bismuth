// A function used as a value keeps the parameter modes of its fn type, so
// bic does not suggest `view` for its large by-copy parameters (following
// that advice broke the build). The run test's output would show the
// warning.
struct Big {
    int a; int b; int c; int d; int e;
    int f; int g; int h; int i; int j;
}

fn handle(Big b) : int { b.a + b.j }

fn serve(fn(Big) : int h, view Big b) : int { h(b) }

fn main() {
    let b = Big { a: 5, b: 0, c: 0, d: 0, e: 0, f: 0, g: 0, h: 0, i: 0, j: 7 };
    print("{serve(handle, b)}");
}
