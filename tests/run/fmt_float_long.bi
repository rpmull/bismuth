// A float whose formatted text is longer than the 64-byte buffer it is
// first written to prints all of it (it read past the buffer before).
fn idf(f64 x) : f64 { x }
fn main() {
    print("[{idf(1e100):.1}]");
    print("[{idf(0.5):.70}]");
    print("[{idf(-1e70):.2e}] [{idf(2.5):.3}] [{idf(1e65):>8.0}]");
}
