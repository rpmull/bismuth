// os on Linux: where environ is.

@cname("dlsym") extern c fn c_dlsym(*u8 handle, *u8 name) : *u8;

// environ is a data symbol: dlsym finds it where an extern declaration
// cannot (bic has no extern variables yet).
fn environ() : **u8 unsafe {
    let p = c_dlsym(mem.null<u8>(), "environ".cstr());
    if mem.isNull(p) { return mem.null<*u8>(); }
    mem.cast<**u8>(p)[0]
}
