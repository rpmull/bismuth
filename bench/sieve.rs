fn main() {
    let n = 50000000usize;
    let mut s = vec![true; n + 1];
    let mut count = 0;
    let mut i = 2;
    while i <= n {
        if s[i] { count += 1; let mut j = i * i; while j <= n { s[j] = false; j += i; } }
        i += 1;
    }
    println!("{}", count);
}
