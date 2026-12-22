// std.esp.irq: interrupts of the chip's devices. (std.esp.gpio's watch is
// the easy way to a pin's edges.)
//
// A handler is a C function that runs between any two instructions of the
// program: it looks whether its device asked, takes the request back there,
// notes what happened in memory of its own (Atomic, or raw memory) and
// calls irq.wake. It must not wait, print, or use strings and lists.

@cname("esp_intr_alloc") extern c fn idfAlloc(i32 source, i32 flags, *u8 handler, *u8 arg, *u8 out) : i32;

// handle has h, the address of an `export c fn f(*u8 arg)` (core.fnAddr(f)),
// called with arg at each interrupt from the device source (a number of the
// chip's interrupt matrix: ETS_..._INTR_SOURCE of the ESP-IDF).
unsafe fn handle(int source, *u8 h, *u8 arg) unsafe {
    // shared, so that a driver of the project may have the source too
    let r = idfAlloc(i32.wrap(source), 1 << 8, h, arg, mem.null<u8>());
    if r != 0 { panic("std.esp.irq: esp_intr_alloc for source {source} failed: {r}"); }
}

// wake ends the wait the program is in, for a handler to call.
fn wake() { core.espWakeIsr(); }
