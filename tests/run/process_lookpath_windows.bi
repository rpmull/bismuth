// std.os.process and std.os.pty on Windows look a program named without a
// path up in the child's PATH (opts.env's when it sets one) before the
// folders CreateProcess searches on its own (this program's, the current
// one, System32). The program copies itself into a temporary folder as
// whoami.exe, a name System32 also has, and as bilookpath.exe, a name no
// other PATH holds, then starts them by bare name with that folder first
// in the child's PATH (#650: a CI step got System32's bash.exe, the WSL
// launcher, although its PATH put Git's bin first).

import std.os;
import std.os.process;
import std.os.pty;
import std.io.fs;

fn main() {
    let args = os.args();
    if args.len() > 1 && args[1] == "--hello" {
        print("hello from the copy");
        return;
    }
    let dir = "{os.env("TEMP") ?? "."}\\bi_lookpath_test";
    if fs.removeAll(dir).isErr() {}
    fs.makeDirAll(dir).expect("makeDirAll");
    defer { if fs.removeAll(dir).isErr() {} }
    let me = fs.read(args[0]).expect("read self");
    for name in ["whoami.exe", "bilookpath.exe"] {
        fs.writeBytes("{dir}\\{name}", me).expect("write copy");
    }
    let path = "{dir};{os.env("PATH") ?? ""}";
    var opts = process.Options {};
    ref opts.env.push(process.EnvVar { name: "PATH", value: path });

    // shadows System32's whoami.exe
    let a = process.run(["whoami", "--hello"], opts).expect("run whoami");
    print("whoami: {a.stdout.trim()}");
    // only in the child's PATH, not this process's
    let b = process.run(["bilookpath", "--hello"], opts).expect("run bilookpath");
    print("bilookpath: {b.stdout.trim()}");
    // a name nothing holds is still NotFound
    match process.run(["bi_no_such_program_xyz"], opts) {
        Ok(_) => print("missing: started?"),
        Err(e) => print("missing: {e}"),
    }
    // the pseudo console takes the same lookup
    var popts = pty.Options {};
    ref popts.setEnv("PATH", path);
    let t = pty.start(["bilookpath", "--hello"], popts).expect("pty start");
    // where ResizePseudoConsole is a stub (some Wine versions) the
    // pseudoconsole relays nothing, and TestWindowsRunPrograms skips the
    // line; on Windows a miss still prints false and fails
    let stub = match t.resize(80, 25) {
        Ok(_) => false,
        Err(e) => e == pty.PtyError.Io("ResizePseudoConsole: HRESULT 80004001"),
    };
    let text = t.readAll().or("read failed");
    let ok = text.contains("hello from the copy");
    if !ok && stub {
        print("pty: E_NOTIMPL from the pseudoconsole");
    } else {
        print("pty: {ok}");
    }
}
