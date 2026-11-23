// std.os.process: closing only a child's stdout or stderr (#366), not
// killing it. A child writing there finds the pipe gone and ends (SIGPIPE
// on Linux and macOS; on Windows its write fails, and this child then
// exits 3), reads after the close fail with NotPiped, and a read another
// task has in flight finishes before the pipe closes. The program runs
// itself (args[0]) as the child, so it behaves the same on Linux and
// Windows.

import std.os;
import std.os.process;

// flood writes lines to fd until a write fails, then exits 3.
fn flood(i32 fd, Duration pause) unsafe {
    let line = "a line of output that the parent stops reading\n";
    loop {
        if core.write(fd, line.cstr(), line.len) <= 0 { os.exit(3); }
        if pause.nanos > 0 && !sleep(pause) { os.exit(4); }
    }
}

fn child(str flag) {
    unsafe {
        if flag == "--flood-out" { flood(1, 0.s); }
        if flag == "--flood-err" { flood(2, 0.s); }
        if flag == "--slow-out" { flood(1, 50.ms); }
    }
}

// drain reads c's stdout until it ends or a read fails, and says how.
fn drain(process.Child c) : str {
    var buf = List<u8>();
    var reads = 0;
    loop {
        ref buf.clear();
        match blocking(() => c.readStdout(ref buf, 4096)) {
            Ok(n) => {
                if n == 0 { return "the end after {reads} reads"; }
                reads += 1;
            },
            Err(e) => { return "{e} after {reads > 0 ? "some" : "no"} reads"; },
        }
    }
}

fn main() : void ! process.ProcessError {
    let a = os.args();
    if a.len > 1 {
        child(a[1]);
        return;
    }
    let me = a[0];

    // stdout: read a little, close it, and the child ends on its next write
    let c = process.start([me, "--flood-out"], { stdout: .pipe })?;
    var buf = List<u8>();
    let n = c.readStdout(ref buf, 100)?;
    c.closeStdout();
    c.closeStdout();
    let st = c.wait()?;
    print("stdout: read {n > 0}, closed, the child ended without success {!st.success()}");
    match c.readStdout(ref buf) {
        Ok(k) => print("  read after closing: {k} bytes"),
        Err(e) => print("  read after closing: {e}"),
    }
    match c.pollStdout(0) {
        Ok(b) => print("  poll after closing: {b}"),
        Err(e) => print("  poll after closing: {e}"),
    }
    match c.readStdoutText() {
        Ok(t) => print("  readStdoutText after closing: {t.len}"),
        Err(e) => print("  readStdoutText after closing: {e}"),
    }

    // stderr the same, with stdout left alone
    let e = process.start([me, "--flood-err"], { stdout: .pipe, stderr: .pipe })?;
    var eb = List<u8>();
    let en = e.readStderr(ref eb, 100)?;
    e.closeStderr();
    let est = e.wait()?;
    print("stderr: read {en > 0}, closed, the child ended without success {!est.success()}");
    match e.readStderr(ref eb) {
        Ok(k) => print("  read after closing: {k} bytes"),
        Err(x) => print("  read after closing: {x}"),
    }
    let rest = e.readStdoutText()?;
    print("  stdout still piped: {rest.len} bytes");

    // a read in flight on another task finishes, then the pipe closes
    let s = process.start([me, "--slow-out"], { stdout: .pipe })?;
    let reader = spawn drain(s);
    sleep(200.ms);
    s.closeStdout();
    let how = await reader;
    let sst = s.wait()?;
    print("in flight: the reader ended with {how}; the child ended without success {!sst.success()}");
}
