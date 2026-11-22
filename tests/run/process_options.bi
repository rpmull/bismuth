// std.os.process: wait while another task writes stdin, terminate,
// polling stdout with a timeout, and the options that start a child in a
// new process group or session or with Windows creation flags. The
// program runs itself (args[0]) as the child, as process_run.bi does, so
// it behaves the same on Linux and Windows.

import std.os;
import std.os.process;

// more than a pipe holds: the writer is still writing when wait starts
const BIG = 300000;

fn countStdin() : int unsafe {
    var total = 0;
    var [4096]u8 tmp;
    loop {
        let n = core.read(0, mem.cast<u8>(mem.addr(tmp)), 4096);
        if n <= 0 { break; }
        total += n;
    }
    total
}

// child does what the flag after the program name asks.
fn child(List<str> a) {
    let flag = a[1];
    if flag == "--slow-count" {
        // start reading late, so the parent's writer waits on a full pipe
        sleep(300.ms);
        unsafe { print("child read {countStdin()} bytes"); }
    } else if flag == "--hello" {
        print("hello from the child");
    } else if flag == "--late" {
        sleep(500.ms);
        print("late hello");
    } else if flag == "--sleep" {
        sleep(30.s);
    }
}

// feed writes data to c's stdin, on a task of its own.
fn feed(process.Child c, str data) : str {
    match c.writeStdin(data) {
        Ok(v) => "ok",
        Err(e) => "{e}",
    }
}

fn text(view List<u8> b) : str {
    var sb = StrBuf.new();
    for ch in b { ref sb.writeByte(ch); }
    ref sb.take()
}

fn main() : void ! process.ProcessError {
    let a = os.args();
    if a.len > 1 {
        child(a);
        return;
    }
    let me = a[0];

    // wait while a write to stdin is in flight on another task: the write
    // ends whole, then stdin is closed and the child reads its end
    var c = process.start([me, "--slow-count"], { stdin: .pipe, stdout: .pipe })?;
    let w = spawn feed(c.clone(), "x".repeat(BIG));
    sleep(100.ms);
    let st = c.wait()?;
    print("writer: {await w}");
    let got = c.readStdoutText()?;
    print("{got.trimEnd()} of {BIG}, {st}");
    match c.writeStdin("more") {
        Ok(v) => print("wrote after wait?"),
        Err(e) => print("write after wait: {e}"),
    }

    // terminate, and again once it has ended
    var s = process.start([me, "--sleep"], { stdout: .discard })?;
    s.terminate()?;
    let ts = s.wait()?;
    print("terminated: success {ts.success()}");
    s.terminate()?;
    print("terminate again: ok");

    // stdout polled with a timeout
    var l = process.start([me, "--late"], { stdout: .pipe })?;
    print("nothing within 50 ms: {!l.pollStdout(50)?}");
    print("something within 20 s: {l.pollStdout(20000)?}");
    var List<u8> buf = [];
    loop {
        if l.readStdout(ref buf)? == 0 { break; }
    }
    print("read: {text(buf).trimEnd()}");
    print("ready at the end: {l.pollStdout(0)?}");
    print("late: {l.wait()?}");
    var d = process.start([me, "--hello"], { stdout: .discard })?;
    match d.pollStdout(0) {
        Ok(v) => print("polled a stream that is not piped?"),
        Err(e) => print("poll not piped: {e}"),
    }
    d.wait()?;

    // creation flags (Windows; nothing elsewhere), a new process group and
    // a new session: the child runs and its output comes back as usual
    let nw = process.run([me, "--hello"], { creationFlags: process.CREATE_NO_WINDOW })?;
    print("no window: {nw.stdout.trimEnd()}, {nw.status}");
    let pg = process.run([me, "--hello"], { newProcessGroup: true })?;
    print("new process group: {pg.stdout.trimEnd()}, {pg.status}");
    let ns = process.run([me, "--hello"], { newSession: true })?;
    print("new session: {ns.stdout.trimEnd()}, {ns.status}");
}
