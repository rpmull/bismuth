// A method call that fails to check reports its own error, not more for
// the calls chained on its result or the local bound to it.
// error: 9:22: error: StrChars has no method nope
// error: 11:15: error: List<i64> has no method nope2
// error: 2 error(s)
fn main() {
    let s = "abc";
    let List<int> xs = [1];
    let n = s.chars().nope().len();
    print("{n}");
    let m = xs.nope2().first();
    print("{m}");
}
