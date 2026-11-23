// Loads the library built from mylib.bi (its path is the argument) and
// calls its export (TestLibrary).
import std.os;
import std.interop.dl;

fn main() {
    let path = os.args()[1];
    unsafe {
        let lib = dl.open(path);
        if lib == null {
            print("cannot load {path}");
            os.exit(1);
        }
        let f = core.bitcast<extern c fn(i64, i64) : i64>(lib.sym("add_twice"));
        print("{f(20, 1)} {f(2, 3)}");
    }
}
