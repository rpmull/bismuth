// Starting a fiber on Apple Silicon. Apple does not support getcontext,
// makecontext and setcontext there, so the fiber's stack is entered
// through bic_fiber_enter, a few instructions the Mach-O linker
// adds to a program that uses them (compiler/mmacho/macho_arm64.bi): it
// sets SP to the stack's top, clears the frame pointer and link register
// (the fiber's outermost frame) and calls fiberMain, which never returns.

@cname("bic_fiber_enter") extern c fn fiberEnter(*u8 f, *u8 sp);

// fiberStart runs fiberMain on the RT_STACK bytes at stack; it does not
// return. uc is unused here.
fn fiberStart(*u8 uc, *u8 stack) unsafe { fiberEnter(core.fnAddr(fiberMain), mem.offset(stack, RT_STACK)); }
