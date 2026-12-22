// A task's first stack on Xtensa: __bi_ctx_switch returns from it into the
// entry as into a caller that made a call8, whose registers the underflow
// handler loads from the stack: a0 to a3 below the switch's frame, a4 to
// a7 below the frame a1 has at -12.
fn espFirst(*u8 top, *u8 entry) : *u8 unsafe {
    let base = (core.bitcast<int>(top) & -16) - 128;
    let p = core.bitcast<*u32>(base);
    for i in 0..32 { p[i] = 0; }
    // the switch's frame is at base + 16, the entry's at base + 64
    p[0] = 0;                                                       // a0
    p[1] = u32.wrap(base + 64);                                     // a1
    p[2] = u32.wrap(core.bitcast<int>(entry));                      // a2
    p[4] = (u32.wrap(core.bitcast<int>(core.fnAddr(espEntry))) & 0x3FFFFFFF) | 0x80000000;
    p[16 - 3] = u32.wrap(base + 128);
    core.bitcast<*u8>(base + 16)
}
