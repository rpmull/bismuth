// a postfix ! followed by an index or a minus parses as an unwrap (#338)
fn get() : List<int>? { [3, 4] }
fn show(int v) { print("{v}"); }

fn main() {
    show(get()![1]);
    let int? a = 5;
    let y = a! - 1;
    print("{get()![0]} {y}");
}
