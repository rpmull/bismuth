// error: 3:32: error: Atomic<str> has no static function new: str does not satisfy Copy (required by type parameter T of its impl)
// an impl's bounds are checked where it is used, not inside std
fn main() { let a = Atomic<str>.new("x"); }
