// Loads panicky.bi's library (its path is the argument), hands it a hook
// that raises its panics here (core.panicForward) and calls it under
// core.panicTrap; then once without a trap, which must still abort with
// the message (TestPanicForward).
import std.os;
import std.interop.dl;

@cname("panichost_raise")
export c fn raise(*u8 p, i64 n) {
    var b = StrBuf.new();
    unsafe { for k in 0..int(n) { ref b.writeByte(mem.offset(p, k)[0]); } }
    panic("library: {b.str()}");
}

fn main() {
    let path = os.args()[1];
    unsafe {
        let lib = dl.open(path) ?? panic("cannot load {path}");
        let forward = core.bitcast<extern c fn(i64) : void>(lib.sym("panicky_forward"));
        let tick = core.bitcast<extern c fn(i32) : i32>(lib.sym("panicky_tick"));
        forward(core.bitcast<i64>(core.fnAddr(raise)));
        var sum = 0;
        let m = core.panicTrap(() => {
            sum += int(tick(1));
            sum += int(tick(4));
        });
        print("{m ?? "none"}; {sum}");
        var caught = 0;
        for k in 0..1000 {
            let r = core.panicTrap(() => { tick(i32(k % 4)); });
            if (r != null) == (k % 4 >= 2) { caught += 1; }
        }
        print("{caught}");
        tick(3);
        print("not reached");
    }
}
