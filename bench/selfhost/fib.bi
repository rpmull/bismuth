// fib.bi in the self-hosted subset: an if-expression for the ternary.
fn fib(int n) : int { if n < 2 { n } else { fib(n - 1) + fib(n - 2) } }
fn main() { print("{fib(35)}"); }
