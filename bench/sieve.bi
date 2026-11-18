fn main() -> {
    let n = 50000000;
    var sieve = List<bool>.withCapacity(n + 1);
    for i in 0..=n { ref sieve.push(true); }
    var count = 0;
    var i = 2;
    while i <= n {
        if sieve[i] {
            count += 1;
            var j = i * i;
            while j <= n {
                sieve[j] = false;
                j += i;
            }
        }
        i += 1;
    }
    print("{count}");
}
