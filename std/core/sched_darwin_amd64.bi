// Starting a fiber on an Intel Mac (and under Rosetta 2): makecontext and
// setcontext, as on Linux. Apple Silicon does without them
// (sched_darwin_arm64.bi).

extern c fn getcontext(*u8 uc) : i32;
extern c fn makecontext(*u8 uc, *u8 f, i32 argc, ...);
extern c fn setcontext(*u8 uc) : i32;

// ucontext_t's uc_stack and uc_link
const UC_STACK_SP = 8;
const UC_STACK_SIZE = 16;
const UC_LINK = 32;

// fiberStart runs fiberMain on the RT_STACK bytes at stack, with uc (a
// ucontext buffer) as scratch; it does not return.
fn fiberStart(*u8 uc, *u8 stack) unsafe {
    getcontext(uc);
    mem.write(mem.cast<*u8>(mem.offset(uc, UC_LINK)), 0, mem.null<u8>());
    mem.write(mem.cast<*u8>(mem.offset(uc, UC_STACK_SP)), 0, stack);
    mem.write(mem.cast<int>(mem.offset(uc, UC_STACK_SIZE)), 0, RT_STACK);
    makecontext(uc, core.fnAddr(fiberMain), 0);
    setcontext(uc);
}
