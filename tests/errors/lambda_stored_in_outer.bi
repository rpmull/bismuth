// error: this lambda captures k by reference and is stored in g, which outlives k
fn main() {
    var fn() : int g = () => 0;
    {
        let k = 5;
        g = () => k;
    }
    print("{g()}");
}
