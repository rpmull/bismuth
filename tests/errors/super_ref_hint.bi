// A mutating base method called through super needs ref too, and the
// hint names super, not the self the call is rewritten to.
// error: 10:48: error: upd mutates super: mark the call with ref (`ref super.upd(...)`)
struct Comp {
    int n = 0;
    virtual fn upd(ref self) : int { self.n += 1; self.n }
}
struct Spin : Comp {
    int k = 0;
    fn upd(ref self) : int { self.k += 1; super.upd() + 10 }
}
fn main() {
    var s = Spin {};
    print("{ref s.upd()}");
}
