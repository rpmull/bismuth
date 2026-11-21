// error: this lambda captures i by reference and is stored in fs, which outlives i
// Each lambda would read the loop's one slot after its iteration (#105, #122).
fn main() {
    var fs = List<fn() : int>();
    for i in 0..3 { ref fs.push(() => i * 10); }
    var tot = 0;
    for f in fs { tot += f(); }
    print("{tot}");
}
