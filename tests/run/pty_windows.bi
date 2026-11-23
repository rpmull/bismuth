// std.os.pty on Windows: cmd.exe in a ConPTY pseudoconsole. Its output is
// VT text (the pseudoconsole repaints the screen with escape sequences),
// so the test looks for what cmd printed rather than comparing it all.

import std.os.pty;

fn main() : void ! pty.PtyError {
    var opts = pty.Options { size: { cols: 100, rows: 30 } };
    ref opts.setEnv("PTY_TEST", "from-env");
    let p = pty.start(["cmd.exe", "/d", "/c", "echo hello-pty %PTY_TEST%"], opts)?;
    print("pid set: {p.pid() > 0}");
    p.resize(120, 40)?;
    print("size: {p.size().cols}x{p.size().rows}");
    let out = p.readAll()?;
    print("output has the line: {out.contains("hello-pty from-env")}");
    print("cmd: {p.wait()?}");

    let ex = pty.start(["cmd.exe", "/d", "/c", "exit 3"])?;
    ex.readAll()?;
    print("exit: {ex.wait()?}");

    // typed input reaches the program: cmd reads a line with set /p
    let rd = pty.start(["cmd.exe", "/d", "/v:on", "/c", "set /p X=name? & echo got-!X!"])?;
    rd.write("bob\r")?;
    let got = rd.readAll()?;
    print("input read back: {got.contains("got-bob")}");
    print("set /p: {rd.wait()?}");

    // kill while another task's read waits: the read ends once the
    // pseudoconsole closes
    let pause = pty.start(["cmd.exe", "/d", "/c", "pause"])?;
    let reader = spawn drain(pause.clone());
    sleep(100.ms);
    pause.kill()?;
    print("reader ended: {(await reader) != "read failed"}");
    print("killed: {pause.wait()?}");

    match pty.start(["no-such-program-pty.exe"]) {
        Ok(q) => print("started a missing program?"),
        Err(e) => print("missing: {e}"),
    }
}

fn drain(pty.Pty p) : str { p.readAll().or("read failed") }
