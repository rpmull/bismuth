// Scheduler pieces for UEFI: there are no fibers, so `spawn` and `async`
// tasks are not available (a task that would start ends the program with
// a message saying so); `parallel for` runs on the program's one thread.
// panicTrap's register save and jump are the setjmp and longjmp the
// image's entry stub defines (compiler/mpe/efi.bi), in a 240-byte buffer.

@cname("__bi_setjmp") extern c fn trapCapture(*u8 jb) : i32;
@cname("__bi_longjmp") extern c fn trapResumeC(*u8 jb, i32 v);

const RT_TRAPBUF = 256;
const RT_CANARY_BYTES = 256;
const RT_STACK_WARM = 16384;

fn trapResume(*u8 ctx) unsafe { trapResumeC(ctx, i32(1)); }

struct PollOs {
    int unused;
}

fn ctxWorkerInit(*Worker w) {}
fn ctxThreadInit(*Worker w) {}
fn ctxThreadExit(*Worker w) {}
fn ctxFiberInit(*Fiber f) {}
fn ctxFiberCool(*Fiber f) {}
fn ctxFiberTrim(*Fiber f) {}
fn ctxStacksReserved() : int { 0 }
fn ctxCheck(*Fiber f) {}

fn ctxSwitchIn(*Worker w, *Fiber f) unsafe { efiFatal("tasks (spawn, async) are not available in a UEFI program"); }
fn ctxSwitchOut(*Worker w, *Fiber f) unsafe { efiFatal("tasks (spawn, async) are not available in a UEFI program"); }

fn pollNow(int fd, bool write) : bool { true }
fn pollArm(*PollDesc pd, bool write) {}
fn pollInit() {}
fn pollRegister(*PollDesc pd) : bool { false }
fn pollDeregister(*PollDesc pd) {}

// pollWait waits up to timeoutNs (-1: a moment) on the clock.
fn pollWait(int timeoutNs) unsafe {
    if timeoutNs > 0 {
        sleepRaw(timeoutNs);
    } else {
        efiPause();
    }
}

fn pollWake() {}
