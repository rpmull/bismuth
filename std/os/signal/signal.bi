// std.os.signal: receiving the process's signals as values (Tokio's
// signal module): SIGTERM, SIGHUP, Ctrl-C and the rest on Linux and macOS;
// Ctrl-C, Ctrl-Break and console close, logoff and shutdown on Windows.
//
//   let sigs = signal.listen([signal.TERM, signal.INT]);
//   for sig in sigs { print("got {signal.name(sig)}"); break; }
//
//   await signal.ctrlC();            // the next Ctrl-C
//
// Listening for a signal replaces what it did by default (a SIGTERM no
// longer ends the process) until reset(sig). The OS's handler only writes
// the signal to a pipe (Unix) or a channel (Windows); one thread reads the
// pipe and passes each signal to every channel listening for it.

struct SigSubs {
    int lock;
    List<Chan<int>> chans;  // listening channels
    List<int> sigs;         // the signal each listens for (parallel to chans)
    List<int> installed;    // signals whose handler is in place
    bool started;
}

fn subs() : *SigSubs unsafe {
    let p = core.static<SigSubs>("signal.subs");
    p
}

// listen returns a channel that receives each of sigs as it arrives.
fn listen(view List<int> sigs) : Chan<int> unsafe {
    let c = Chan<int>.unbounded();
    let s = subs();
    core.spinLock(mem.addr(s[0].lock));
    if !s[0].started {
        s[0].chans = List<Chan<int>>();
        s[0].sigs = List<int>();
        s[0].installed = List<int>();
        s[0].started = true;
        sigStart();
    }
    for sig in sigs {
        ref s[0].chans.push(c.clone());
        ref s[0].sigs.push(sig);
        if !s[0].installed.contains(sig) {
            ref s[0].installed.push(sig);
            sigInstall(sig);
        }
    }
    core.spinUnlock(mem.addr(s[0].lock));
    c
}

// deliver passes sig to every channel listening for it (from the
// signal-reading thread).
fn deliver(int sig) unsafe {
    let s = subs();
    core.spinLock(mem.addr(s[0].lock));
    var i = 0;
    while i < s[0].chans.len() {
        if s[0].sigs[i] == sig {
            if s[0].chans[i].isClosed() {
                ref s[0].chans.swapRemove(i);
                ref s[0].sigs.swapRemove(i);
                continue;
            }
            s[0].chans[i].trySend(sig);
        }
        i += 1;
    }
    core.spinUnlock(mem.addr(s[0].lock));
}

// reset gives sig its default action back; channels listening for it get
// nothing more.
fn reset(int sig) unsafe {
    let s = subs();
    core.spinLock(mem.addr(s[0].lock));
    if s[0].started {
        var i = 0;
        while i < s[0].chans.len() {
            if s[0].sigs[i] == sig {
                ref s[0].chans.swapRemove(i);
                ref s[0].sigs.swapRemove(i);
                continue;
            }
            i += 1;
        }
        var j = 0;
        while j < s[0].installed.len() {
            if s[0].installed[j] == sig {
                ref s[0].installed.swapRemove(j);
                sigDefault(sig);
                break;
            }
            j += 1;
        }
    }
    core.spinUnlock(mem.addr(s[0].lock));
}

// ctrlC waits for the next Ctrl-C (SIGINT); false if the task was
// cancelled first.
async fn ctrlC() : bool {
    var l = List<int>();
    ref l.push(INT);
    let c = listen(l);
    let got = c.recv();
    c.close();
    got != null
}

// shutdown waits for a request to stop: SIGTERM, SIGINT or SIGHUP (on
// Windows Ctrl-C, Ctrl-Break, or the console closing, logoff or
// shutdown); returns the signal, or -1 if the task was cancelled first.
async fn shutdown() : int {
    var l = List<int>();
    ref l.push(TERM);
    ref l.push(INT);
    ref l.push(HUP);
    let c = listen(l);
    let got = c.recv();
    c.close();
    got ?? -1
}

// name is a signal's name ("SIGTERM").
fn name(int sig) : str {
    if sig == INT { return "SIGINT"; }
    if sig == TERM { return "SIGTERM"; }
    if sig == HUP { return "SIGHUP"; }
    if sig == QUIT { return "SIGQUIT"; }
    if sig == USR1 { return "SIGUSR1"; }
    if sig == USR2 { return "SIGUSR2"; }
    if sig == WINCH { return "SIGWINCH"; }
    if sig == CHLD { return "SIGCHLD"; }
    if sig == ALRM { return "SIGALRM"; }
    "signal {sig}"
}
