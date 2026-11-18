// error: parallel for: iterations may only write to their own element
fn main() -> {
    var total = 0;
    parallel for i in 0..100 {
        total += i;
    }
}
