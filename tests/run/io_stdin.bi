// std.io.stdin: the program runs itself (args[0]) as a child with its
// standard input piped in, a flag saying how to read it: prompts and
// lines with LF, CRLF, an empty line and no newline at the end; input far
// longer than the buffer; and readLine, lines and readAll mixed.

import std.io.stdin;
import std.os;
import std.os.process;

fn child(str flag) {
    if flag == "--ask" {
        let name = stdin.prompt("name? ") ?? "nobody";
        let age = (stdin.prompt("age? ") ?? "").trim().parseInt().or(0);
        print("");
        print("hello {name}, next year {age + 1}");
        var n = 0;
        for line in stdin.lines() {
            print("[{line}]");
            n += 1;
        }
        print("{n} more lines, then {stdin.readLine() == null ? "the end" : "more?"}");
    } else if flag == "--many" {
        var n = 0;
        var sum = 0;
        for line in stdin.lines() {
            n += 1;
            sum += line.sub(5, line.len()).parseInt().or(0);
        }
        print("{n} lines, numbers adding up to {sum}");
    } else if flag == "--mixed" {
        let first = stdin.readLine() ?? "";
        let rest = stdin.readAll();
        print("first [{first}], then {rest.len()} bytes: [{rest.trimEnd()}]");
        print("after the end: readLine {stdin.readLine() == null ? "null" : "?"}, readAll [{stdin.readAll()}]");
    } else if flag == "--empty" {
        print("readLine on no input: {stdin.readLine() == null ? "null" : "?"}");
    }
}

fn run(str flag, str input) : void ! process.ProcessError {
    let me = os.args()[0];
    let c = process.start([me, flag], { stdin: .pipe, stdout: .pipe })?;
    let out = c.output(input)?;
    print("{flag}:");
    for l in out.stdout.trimEnd().split("\n") { print("  {l}"); }
}

fn main() : void ! process.ProcessError {
    let a = os.args();
    if a.len() > 1 {
        child(a[1]);
        return;
    }
    run("--ask", "Ryan\r\n41\nfirst\r\n\nlast, no newline")?;

    // 3000 lines: far more than the 4096-byte buffer holds at once
    var big = StrBuf.new();
    for i in 0..3000 { ref big.write("line {i}\n"); }
    run("--many", ref big.take())?;

    run("--mixed", "one\ntwo\nthree\n")?;
    run("--empty", "")?;
}
