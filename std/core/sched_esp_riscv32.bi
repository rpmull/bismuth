// A task's first stack on RV32: what __bi_ctx_switch loads from it, ra (the
// entry, which calls s0) and s0 to s11.
fn espFirst(*u8 top, *u8 entry) : *u8 unsafe {
    let sp = mem.cast<u32>(mem.offset(core.bitcast<*u8>(core.bitcast<int>(top) & -16), -64));
    for i in 0..16 { sp[i] = 0; }
    sp[0] = u32.wrap(core.bitcast<int>(core.fnAddr(espEntry)));
    sp[1] = u32.wrap(core.bitcast<int>(entry));
    mem.cast<u8>(sp)
}
