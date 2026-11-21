// Signals on Windows: console control events, reported as the POSIX
// signals they stand for. Ctrl-C is INT, Ctrl-Break is QUIT, and closing
// the console, logging off and shutting down are HUP, TERM and TERM. The
// handler runs on a thread Windows starts for it, and delivers directly.
// A process has about 5 seconds after HUP or TERM before Windows ends it.

@link("kernel32") extern c fn SetConsoleCtrlHandler(*u8 handler, i32 add) : i32;

const HUP = 1;
const INT = 2;
const QUIT = 3;
const ALRM = 14;
const TERM = 15;
// not sent on Windows; here so code naming them builds everywhere
const USR1 = 10;
const USR2 = 12;
const CHLD = 17;
const WINCH = 28;

fn wanted() : *int unsafe { core.static<int>("signal.wanted") }

export c fn bicConsoleCtrl(u32 kind) : i32 unsafe {
    var sig = 0;
    if kind == 0 { sig = INT; }        // CTRL_C_EVENT
    if kind == 1 { sig = QUIT; }       // CTRL_BREAK_EVENT
    if kind == 2 { sig = HUP; }        // CTRL_CLOSE_EVENT
    if kind == 5 || kind == 6 { sig = TERM; } // CTRL_LOGOFF_EVENT, CTRL_SHUTDOWN_EVENT
    if sig == 0 || core.atomicLoad(wanted()) & (1 << sig) == 0 { return 0; }
    deliver(sig);
    if sig == HUP || sig == TERM {
        // returning ends the process: give the program time to stop
        sleepRaw(4000000000);
    }
    1
}

fn sigStart() unsafe { SetConsoleCtrlHandler(core.fnAddr(bicConsoleCtrl), 1); }

fn sigInstall(int sig) unsafe {
    loop {
        let old = core.atomicLoad(wanted());
        if core.atomicCas(wanted(), old, old | (1 << sig)) { return; }
    }
}

fn sigDefault(int sig) unsafe {
    loop {
        let old = core.atomicLoad(wanted());
        if core.atomicCas(wanted(), old, old & ~(1 << sig)) { return; }
    }
}
