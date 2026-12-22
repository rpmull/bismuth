// The poller of a program of its own: there are no descriptors, so a wait
// ends by the clock or by an interrupt's handler.

struct PollOs {
    int unused;
}

fn pollNow(int fd, bool write) : bool { true }
fn pollArm(*PollDesc pd, bool write) {}
fn pollInit() {}
fn pollRegister(*PollDesc pd) : bool { false }
fn pollDeregister(*PollDesc pd) {}
fn espReady(int fd, bool write, int ns) : bool { true }
fn espNonBlocking(int fd) {}

// espWakeIsr is pollWake for an interrupt's handler.
fn espWakeIsr() unsafe { pollWake(); }

fn espWaitSome(int left) unsafe { espDoze(left); }
