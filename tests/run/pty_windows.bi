// std.os.pty on Windows: cmd.exe in a ConPTY pseudoconsole. Its output is
// VT text (the pseudoconsole repaints the screen with escape sequences),
// so the test looks for what cmd printed rather than comparing it all.

import std.os.pty;

fn main() : void ! pty.PtyError {
    var opts = pty.Options { size: { cols: 100, rows: 30 } };
    ref opts.setEnv("PTY_TEST", "from-env");
    let p = pty.start(["cmd.exe", "/d", "/c", "echo hello-pty %PTY_TEST%"], opts)?;
    print("pid set: {p.pid() > 0}");
    // Wine's ResizePseudoConsole is a stub that returns E_NOTIMPL: the
    // line says so, and TestWindowsRunPrograms reports it as a skip under
    // Wine. On Windows it doesn't match pty_windows.out, so TestRun fails.
    var stub = false;
    match p.resize(120, 40) {
        Ok(_) => print("size: {p.size().cols}x{p.size().rows}"),
        Err(e) => {
            if e != pty.PtyError.Io("ResizePseudoConsole: HRESULT 80004001") { return e; }
            print("size: E_NOTIMPL from ResizePseudoConsole");
            stub = true;
        },
    }
    let out = p.readAll()?;
    relayed("output has the line", out.contains("hello-pty from-env"), stub);
    print("cmd: {p.wait()?}");

    let ex = pty.start(["cmd.exe", "/d", "/c", "exit 3"])?;
    ex.readAll()?;
    print("exit: {ex.wait()?}");

    // typed input reaches the program: cmd reads a line with set /p
    let rd = pty.start(["cmd.exe", "/d", "/v:on", "/c", "set /p X=name? & echo got-!X!"])?;
    rd.write("bob\r")?;
    let got = rd.readAll()?;
    relayed("input read back", got.contains("got-bob"), stub);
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

// relayed prints whether text went through the pseudoconsole. Where
// ResizePseudoConsole is a stub (some Wine versions) the pseudoconsole
// relays nothing either, so a miss there is reported the same way and
// TestWindowsRunPrograms skips the line; on Windows a miss fails.
fn relayed(str label, bool ok, bool stub) {
    if !ok && stub {
        print("{label}: E_NOTIMPL from the pseudoconsole");
    } else {
        print("{label}: {ok}");
    }
}
