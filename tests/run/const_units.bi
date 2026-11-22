// const unit literals (#329): 10.s, 250.ms * 4, 4.mb and 90.deg are constants
const X = 10.s;
const Y = 250.ms * 4;
const Z = 4.mb;
const W = X + Y;
const A = 90.deg;
const F = 1.5.s;
const int K = 2.kb;
fn main() {
    print("{X} {Y} {Z} {W} {A} {F} {K}");
    assert(X.nanos == 10000000000, "X");
    assert(W.millis() == 11000, "W");
}
