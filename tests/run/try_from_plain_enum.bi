// ? converting a payload-less error enum through a `from` variant wrote
// the error's address (8 bytes) into its 4-byte payload, past the end of
// the 16-byte result: this program segfaulted at -O2
enum Inner { A, B }
enum Outer { from Inner, C }
enum Rich { X(int n), Y }
enum Wrap { from Rich, Z }

fn inner() : int ! Inner { return Inner.B; }
fn outer() : int ! Outer {
    let v = inner()?;
    v
}
fn rich() : int ! Rich { return Rich.Y; }
fn wrap() : int ! Wrap {
    let v = rich()?;
    v
}

fn main() {
    print("{outer()} {wrap()}");
    match outer() {
        Ok(v) => print("ok {v}"),
        Err(e) => print("err {e}"),
    }
}
