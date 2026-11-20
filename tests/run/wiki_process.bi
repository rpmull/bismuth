// The complete program on wiki/System-Modules.md#process.

import std.os;
import std.os.process;

// As the child, it shouts back its input, says where the greeting came
// from, and fails on purpose.
fn child() unsafe {
    var [256]u8 buf;
    let n = core.read(0, mem.cast<u8>(mem.addr(buf)), 256);
    let input = n > 0 ? core.strFromBytes(mem.cast<u8>(mem.addr(buf)), n) : "";
    print("{os.env("GREETING") ?? "hi"}, {input.toUpper()}!");
    eprint("a warning on stderr");
    os.exit(3);
}

fn main() : void ! process.ProcessError {
    let args = os.args();
    if args.len > 1 && args[1] == "--child" {
        unsafe { child(); }
    }

    var opts = process.Options { stdin: .pipe, stdout: .pipe, stderr: .pipe };
    ref opts.setEnv("GREETING", "hello");
    let c = process.start([args[0], "--child"], opts)?;
    let out = c.output("world")?;
    print("stdout: {out.stdout.trimEnd()}");
    print("stderr: {out.stderr.trimEnd()}");
    print("status: {out.status}, success: {out.status.success()}");

    match process.run(["surely-not-installed-anywhere"]) {
        Ok(r) => print("it ran?"),
        Err(e) => print("error: {e}"),
    }
}
