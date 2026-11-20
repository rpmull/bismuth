// std.os.process: the program runs itself (args[0]) as the child, with a
// flag saying what to do, so it needs no system tools and behaves the
// same on Linux and Windows.

import std.io.fs;
import std.os;
import std.os.process;

const BIG = 1500000;   // bytes on each of stdout and stderr, past any pipe buffer

// pattern is BIG bytes that are not all the same: byte i is 'a' + i % 23.
fn pattern(int n) : str {
    var b = StrBuf.withCapacity(n);
    for i in 0..n { ref b.writeByte(u8.wrap(97 + i % 23)); }
    ref b.take()
}

fn checksum(view str s) : int {
    var h = 0;
    for i in 0..s.len { h = (h * 31 + int(s.byteAt(i))) % 1000000007; }
    h
}

fn writeFd(i32 fd, view str s) unsafe { core.writeAll(fd, s.cstr(), s.len); }

// child does what the flag after the program name asks.
fn child(List<str> a) {
    let flag = a[1];
    if flag == "--exit" {
        os.exit(a[2].parseInt().or(99));
    } else if flag == "--hello" {
        print("hello from the child");
    } else if flag == "--echo" {
        // copy stdin to stdout, upper-cased, until the end of the input
        let input = readStdin();
        printRaw(input.toUpper());
    } else if flag == "--big" {
        // stdout and stderr in turns, 64 KB at a time: a parent reading only
        // one of them would leave the child stuck on the other
        let s = pattern(BIG);
        var off = 0;
        while off < BIG {
            let n = BIG - off < 65536 ? BIG - off : 65536;
            unsafe {
                writeFd(1, s.sub(off, off + n));
                writeFd(2, s.sub(off, off + n));
            }
            off += n;
        }
    } else if flag == "--env" {
        for i in 2..a.len { print("{a[i]}={os.env(a[i]) ?? "<unset>"}"); }
    } else if flag == "--env-nested" {
        // the variables set by the parent, changed again for a grandchild
        var o = process.Options {};
        ref o.removeEnv("PROC_B");
        ref o.setEnv("PROC_C", "three");
        let r = process.run([a[0], "--env", "PROC_A", "PROC_B", "PROC_C"], o).expect("nested run");
        printRaw(r.stdout);
        var cleared = process.Options { clearEnv: true };
        ref cleared.setEnv("PROC_D", "four");
        let r2 = process.run([a[0], "--env", "PROC_A", "PROC_D"], cleared).expect("cleared run");
        printRaw(r2.stdout);
    } else if flag == "--where" {
        // relative to tests/run, then to tests/ when the parent set cwd ".."
        print("in run/: {fs.exists("process_run.bi")}, in tests/: {fs.exists("run/process_run.bi")}");
    } else if flag == "--args" {
        for i in 2..a.len { print("<{a[i]}>"); }
    } else if flag == "--sleep" {
        sleep(30.s);
    } else if flag == "--stderr" {
        eprint("to stderr");
        print("to stdout");
        os.exit(7);
    }
}

fn readStdin() : str unsafe {
    var b = StrBuf.new();
    var [4096]u8 tmp;
    loop {
        let n = core.read(0, mem.cast<u8>(mem.addr(tmp)), 4096);
        if n <= 0 { break; }
        ref b.writeBytes(mem.cast<u8>(mem.addr(tmp)), n);
    }
    ref b.take()
}

fn main() : void ! process.ProcessError {
    let a = os.args();
    if a.len > 1 {
        child(a);
        return;
    }
    let me = a[0];

    // exit codes
    for code in [0, 1, 3, 42, 255] {
        let r = process.run([me, "--exit", "{code}"])?;
        print("exit {code}: {r.status}, success {r.status.success()}");
    }

    // stdout and stderr apart
    let r = process.run([me, "--stderr"])?;
    print("stderr test: {r.status} out [{r.stdout.trimEnd()}] err [{r.stderr.trimEnd()}]");

    // inherited stdout: the child writes into this program's output, after
    // what this program printed before starting it
    print("before the child");
    var c = process.start([me, "--hello"])?;
    let st = c.wait()?;
    print("after the child: {st}");

    // a discarded stdout
    var q = process.start([me, "--hello"], { stdout: .discard })?;
    print("discarded: {q.wait()?}");

    // stdin through a pipe, read back in pieces
    var e = process.start([me, "--echo"], { stdin: .pipe, stdout: .pipe })?;
    e.writeStdin("hello\n")?;
    e.writeStdin("world\n")?;
    e.closeStdin();
    var List<u8> got = [];
    loop {
        if e.readStdout(ref got, 3)? == 0 { break; }
    }
    print("echo: {got.len} bytes, {e.wait()?}");
    var sb = StrBuf.new();
    for ch in got { ref sb.writeByte(ch); }
    print("echo text: {sb.str().trimEnd().replace("\n", "|")}");

    // a large input fed while the output is read: neither waits on the other
    let input = pattern(BIG);
    var e2 = process.start([me, "--echo"], { stdin: .pipe, stdout: .pipe })?;
    let o2 = e2.output(input)?;
    print("big echo: {o2.stdout.len} bytes, same {o2.stdout == input.toUpper()}, {o2.status}");

    // over 1 MB on stdout and stderr at once
    let big = process.run([me, "--big"])?;
    let want = checksum(pattern(BIG));
    print("big: out {big.stdout.len} err {big.stderr.len}, sums match {checksum(big.stdout) == want && checksum(big.stderr) == want}");

    // the environment: set, remove and clear, through two generations
    var envOpts = process.Options {};
    ref envOpts.setEnv("PROC_A", "one");
    ref envOpts.setEnv("PROC_B", "two words");
    let env = process.run([me, "--env-nested"], envOpts)?;
    printRaw(env.stdout);
    let plain = process.run([me, "--env", "PROC_A"])?;
    printRaw(plain.stdout);

    // the working directory
    let here = process.run([me, "--where"])?;
    printRaw(here.stdout);
    let up = process.run([me, "--where"], { cwd: ".." })?;
    printRaw(up.stdout);

    // arguments that need quoting on Windows: spaces, quotes, backslashes
    // before quotes and at the end, empty ones, tabs, UTF-8
    let List<str> tricky = [
        "plain", "two words", "", "q\"uote", "back\\slash", "trail\\", "trail two\\\\",
        "\\\"lead", "both \\\" x", "\"\"", "\\\\\"\\\\", "tab\there", "ünï cødé", "a&b|c<d>e^f", "%PATH%",
    ];
    var List<str> argv = [me, "--args"];
    for t in tricky { ref argv.push(t); }
    let echoed = process.run(argv)?;
    printRaw(echoed.stdout);
    var lines = echoed.stdout.split("\n");
    var same = true;
    for i in 0..tricky.len {
        if lines[i] != "<{tricky[i]}>" { same = false; }
    }
    print("arguments came back unchanged: {same}");

    // tryWait, kill and wait
    var s = process.start([me, "--sleep"], { stdout: .discard })?;
    print("pid set: {s.pid() > 0}");
    print("running: {s.tryWait()? == null}");
    s.kill()?;
    let ks = s.wait()?;
    print("killed: success {ks.success()}");
    print("tryWait after: {s.tryWait()? != null}");
    s.kill()?;
    print("kill again: ok");

    // errors
    match process.run(["no-such-program-bismuth-test"]) {
        Ok(o) => print("ran a missing program?"),
        Err(err) => print("missing program: {err}"),
    }
    match process.run([me, "--hello"], { cwd: "no-such-dir-bismuth-test" }) {
        Ok(o) => print("ran in a missing directory?"),
        Err(err) => print("missing directory: {err}"),
    }
    match process.run([]) {
        Ok(o) => print("ran nothing?"),
        Err(err) => print("no program: {err}"),
    }
    var nope = process.start([me, "--hello"], { stdout: .discard })?;
    var List<u8> buf = [];
    match nope.readStdout(ref buf) {
        Ok(n) => print("read a stream that is not piped?"),
        Err(err) => print("not piped: {err}"),
    }
    nope.wait()?;
}
