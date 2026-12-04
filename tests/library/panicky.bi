// A library whose export panics deep inside (TestPanicForward): with
// panicForward set by its host, the panic goes to the host's trap.

@cname("panicky_forward")
export c fn panickyForward(i64 hook) {
    unsafe { core.panicForward(core.bitcast<extern c fn(*u8, i64) : void>(hook)); }
}

fn deep(int n, int i) : int {
    if n > 0 { return deep(n - 1, i) + 1; }
    let List<int> xs = [1, 2];
    xs[i]
}

@cname("panicky_tick")
export c fn panickyTick(i32 i) : i32 { i32(deep(20, int(i))) }
