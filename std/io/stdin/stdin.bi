// stdin: the program's standard input, read a line at a time or whole:
// what someone types at the terminal, or what is piped in.
//
//     import std.io.stdin;
//
//     let name = stdin.prompt("Your name: ") ?? "nobody";    // null at end of input
//     let age = (stdin.prompt("Age: ") ?? "").trim().parseInt().or(0);
//     for line in stdin.lines() { ... }                      // the rest, line by line
//
// Every call reads through one buffer kept for the whole program, so
// readLine, prompt, lines and readAll can be mixed without losing input
// between them. A line ends at "\n", which is not returned, and a "\r"
// before it (Windows, or a CRLF file) is dropped too. Bytes come through
// as they are: UTF-8 in, UTF-8 out. Read from one thread at a time.

const BUF = 4096;

// InBuf is the input read so far and not yet returned.
struct InBuf {
    [4096]u8 data;
    int pos;
    int len;
}

priv fn state() : *InBuf unsafe { core.static<InBuf>("io.stdin") }

priv fn base(*InBuf b) : *u8 unsafe { mem.cast<u8>(mem.addr(b[0].data)) }

// fill reads more input into an empty buffer, and reports whether there
// was any. The end of input is not remembered, so a terminal can be read
// again after Ctrl+D (Ctrl+Z on Windows).
priv fn fill(*InBuf b) : bool unsafe {
    let n = core.read(0, base(b), BUF);
    if n <= 0 { return false; }
    b[0].pos = 0;
    b[0].len = n;
    true
}

// readLine waits for a line and returns it without its line ending, or
// null at the end of input. An empty line is "", not null. Anything
// printed without a newline (a prompt) is shown first.
fn readLine() : str? {
    unsafe {
        core.flushStdout();
        let b = state();
        var out = StrBuf.new();
        var got = false;
        loop {
            if b[0].pos >= b[0].len {
                if !fill(b) {
                    if !got { return null; }
                    break;
                }
            }
            got = true;
            var i = b[0].pos;
            while i < b[0].len && b[0].data[i] != 10 { i += 1; }
            ref out.write(core.strFromBytes(mem.offset(base(b), b[0].pos), i - b[0].pos));
            if i < b[0].len {
                b[0].pos = i + 1;
                break;
            }
            b[0].pos = b[0].len;
        }
        let s = ref out.take();
        let n = s.len();
        n > 0 && s.byteAt(n - 1) == 13 ? s.sub(0, n - 1) : s
    }
}

// prompt prints question (without a newline) and reads the answer:
// readLine's line, or null at the end of input.
fn prompt(str question) : str? {
    printRaw(question);
    readLine()
}

// readAll reads everything left, up to the end of input.
fn readAll() : str {
    unsafe {
        core.flushStdout();
        let b = state();
        var out = StrBuf.new();
        loop {
            if b[0].pos < b[0].len {
                ref out.write(core.strFromBytes(mem.offset(base(b), b[0].pos), b[0].len - b[0].pos));
                b[0].pos = b[0].len;
            }
            if !fill(b) { break; }
        }
        ref out.take()
    }
}

// Lines goes through the input a line at a time: for line in stdin.lines().
struct Lines {}

impl Lines {
    fn next(ref self) : str? { readLine() }
}

// lines is every line left, until the end of input.
fn lines() : Lines { Lines {} }
