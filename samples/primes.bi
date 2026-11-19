// Number crunching: a sieve of Eratosthenes, gcd by recursion, and
// Collatz sequence lengths. The same program bic benchmarks against C.
//
//   bic run primes.bi
//   bic build -O 3 primes.bi && ./primes      (x86-64 Linux)

fn sieve(int n) : List<bool> -> {
    var isPrime = List<bool>.withCapacity(n + 1);
    for i in 0..=n { ref isPrime.push(i >= 2); }
    var i = 2;
    while i * i <= n {
        if isPrime[i] {
            var j = i * i;
            while j <= n {
                isPrime[j] = false;
                j += i;
            }
        }
        i += 1;
    }
    isPrime
}

fn gcd(int a, int b) : int -> b == 0 ? a : gcd(b, a % b);

fn collatzSteps(int start) : int -> {
    var n = start;
    var steps = 0;
    while n != 1 {
        n = n % 2 == 0 ? n / 2 : 3 * n + 1;
        steps += 1;
    }
    steps
}

fn main() -> {
    let limit = 10000;
    let isPrime = sieve(limit);
    var count = 0;
    var first = List<int>();
    for i in 0..=limit {
        if isPrime[i] {
            count += 1;
            if first.len < 10 { ref first.push(i); }
        }
    }
    print("{count} primes up to {limit}; the first ten: {first}");

    print("gcd(1071, 462) = {gcd(1071, 462)}, gcd(17, 5) = {gcd(17, 5)}");

    var best = 1;
    var bestSteps = 0;
    for n in 1..1000 {
        let s = collatzSteps(n);
        if s > bestSteps {
            best = n;
            bestSteps = s;
        }
    }
    print("below 1000, {best} takes the most Collatz steps: {bestSteps}");
}
