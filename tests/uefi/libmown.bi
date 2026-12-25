// libmown: a program's own export c fn takes the place of std's C math
// function of that name, for std's callers too, and the others stay std's.
import testio;

@cname("cosh") export c fn ownCosh(f64 x) : f64 { x + 40.0 }
@cname("cosh") @link("libm.so.6") extern c fn cCosh(f64 x) : f64;
@cname("sinh") @link("libm.so.6") extern c fn cSinh(f64 x) : f64;

fn main() {
    unsafe { testio.begin(); }
    let f64 two = f64("two".len() - 1);
    let own = cCosh(two);
    let std = cSinh(two);
    print("cosh {own} sinh {std}");
    unsafe { testio.finish(own == 42.0 && std == 3.626860407847019); }
}
