// std.os.pty on Linux: a shell in a pseudo-terminal sees a terminal on
// stdin and stdout of the size set, its output is read back (with "\r\n"
// line ends), resize reaches it, typed input is echoed and read, exit
// codes and a kill from another task while a read waits.

import std.os.pty;
import std.os.process;

// lines is the output with the terminal's "\r" dropped, one line a list item.
fn lines(view str s) : List<str> {
    var List<str> out = [];
    for l in s.replace("\r", "").split("\n") {
        if !l.isEmpty() { ref out.push(l); }
    }
    out
}

fn show(str label, view str s) {
    for l in lines(s) { print("{label}: {l}"); }
}

fn text(view List<u8> b) : str {
    var sb = StrBuf.new();
    for ch in b { ref sb.writeByte(ch); }
    ref sb.take()
}

fn drain(pty.Pty p) : str {
    p.readAll().or("read failed")
}

fn main() : void ! pty.PtyError {
    // a terminal, its size, TERM from the options
    var opts = pty.Options { size: { cols: 100, rows: 30 } };
    ref opts.setEnv("TERM", "xterm-256color");
    let sh = pty.start(["/bin/sh", "-c", "test -t 0 && echo stdin tty; test -t 1 && echo stdout tty; stty size; echo $TERM"], opts)?;
    print("pid set: {sh.pid() > 0}");
    show("sh", sh.readAll()?);
    print("sh: {sh.wait()?}");

    // resize before the shell asks; the typed line is echoed by the
    // terminal as it is written, before the shell reads it
    let rs = pty.start(["/bin/sh", "-c", "read x; stty size; echo got $x"], { size: { cols: 80, rows: 24 } })?;
    rs.resize(120, 40)?;
    print("size: {rs.size().cols}x{rs.size().rows}");
    rs.write("hi\r")?;
    show("resize", rs.readAll()?);
    print("resize: {rs.wait()?}");

    // cat echoes what it reads; Ctrl+D ends its input
    let cat = pty.start(["cat"])?;
    cat.write("abc\r")?;
    var List<u8> buf = [];
    while buf.countWhere(b => b == 10) < 2 {
        if cat.read(ref buf)? == 0 { break; }
    }
    let seen = text(buf);
    show("cat", seen);
    cat.write("\x04")?;
    show("cat rest", cat.readAll()?);
    print("cat: {cat.wait()?}");

    // exit codes, the working directory, a program not found
    let ex = pty.start(["/bin/sh", "-c", "exit 7"])?;
    ex.readAll()?;
    print("exit: {ex.wait()?}");
    let wd = pty.start(["pwd"], { cwd: "/" })?;
    show("pwd", wd.readAll()?);
    wd.wait()?;
    match pty.start(["no-such-program-pty"]) {
        Ok(p) => print("spawned a missing program?"),
        Err(e) => print("missing: {e}"),
    }
    match pty.start(["pwd"], { cwd: "/no/such/dir" }) {
        Ok(p) => print("spawned in a missing directory?"),
        Err(e) => print("missing dir: {e}"),
    }

    // kill while another task's read waits: the read ends with the end
    let sl = pty.start(["sleep", "30"])?;
    let reader = spawn drain(sl.clone());
    sleep(50.ms);
    sl.kill()?;
    print("reader: {(await reader).len}");
    print("killed: {sl.wait()?}");

    // close wakes a read in progress; writes then fail
    let cl = pty.start(["sleep", "30"])?;
    let r2 = spawn drain(cl.clone());
    sleep(50.ms);
    cl.close();
    print("closed reader: {(await r2).len}");
    match cl.write("x") {
        Ok(v) => print("wrote after close?"),
        Err(e) => print("write after close: {e}"),
    }
    // closing the master hung up the session (SIGHUP); kill makes sure
    cl.kill()?;
    let cs = cl.wait()?;
    print("closed: by a signal {cs.signal != null}");
    let st = sl.tryWait()?;
    print("tryWait after wait: {st != null}");
}
