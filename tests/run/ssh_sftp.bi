// std.net.ssh.sftp in process: the client against the server, over an
// SSH connection on loopback, serving a directory beside this test.
// Whole-file transfers (pipelined), files read and written by offset,
// attributes, listings, renames, path confinement, a read-only server,
// two transfers at once on one session, and errors.
import std.io.fs;
import std.net;
import std.net.ssh;
import std.net.ssh.sftp;

const ROOT = "ssh_sftp.tmp";

fn pattern(int n, int seed) : List<u8> {
    var b = List<u8>.withCapacity(n);
    for i in 0..n { ref b.push(u8.wrap(i * 13 + seed + (i >> 11))); }
    b
}

fn same(view List<u8> a, view List<u8> b) : bool {
    if a.len() != b.len() { return false; }
    for i in 0..a.len() { if a[i] != b[i] { return false; } }
    true
}

fn handle(view ssh.Session s) {
    if s.mode != "subsystem" { return; }
    let opts = s.command == "sftp-ro" ? sftp.ServeOptions { readOnly: true } : sftp.ServeOptions {};
    match await sftp.serve(s.channel, ROOT, opts) {
        Ok(v) => {},
        // main cancels the server once the client is done: a session that
        // has not yet seen its channel close (on a slow machine) ends so
        Err(e) => if e.message() != "ssh: cancelled" { print("server: {e.message()}"); },
    }
}

async fn fetch(sftp.Sftp f, str path) : List<u8> ! sftp.SftpError { await f.read(path) }

fn names(view List<sftp.DirEntry> es) : str {
    var n = List<str>();
    for e in es { ref n.push(e.attrs.isDir() ? "{e.name}/" : "{e.name}:{e.attrs.size}"); }
    n.sorted().asSlice().join(" ")
}

fn main() : void ! sftp.SftpError {
    let ignored = fs.makeDir(ROOT);
    var cfg = ssh.ServerConfig.new([ssh.PrivateKey.generateEd25519()?]);
    ref cfg.onPassword((str u, str p) => p == "pw");
    ref cfg.onSession(handle);
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let server = spawn ssh.serve(l, cfg);
    let c = await ssh.connect("127.0.0.1:{l.port()}", ssh.Config { checkHostKey: ssh.acceptAnyHostKey })?;
    let auth = await c.authPassword("me", "pw")?;
    let f = await sftp.open(c)?;
    print("version {f.version()} posix-rename {f.hasExtension("posix-rename@openssh.com")} fsync {f.hasExtension("fsync@openssh.com")}");

    // whole files, pipelined both ways
    await f.mkdir("data")?;
    let big = pattern(5000000, 1);
    await f.write("data/big.bin", big)?;
    print("big.bin round trip {same(await f.read("/data/big.bin")?, big)}");
    await f.writeText("data/hello.txt", "hello, sftp\n")?;
    print("hello.txt: {(await f.readText("data/./hello.txt")?).trim()}");
    await f.write("data/empty", List<u8>())?;
    print("empty: {(await f.read("data/empty")?).len()} bytes");
    let st = await f.stat("data/big.bin")?;
    print("stat: size {st.size} file {st.isFile()} dir {st.isDir()} mode {sftp.modeString(st.permissions).sub(0, 3)}");
    print("data is a directory {(await f.stat("data")?).isDir()}");

    // offsets: readAt, writeAt, sequential reads, append
    var h = await f.openFile("data/hello.txt", sftp.READ | sftp.WRITE)?;
    await h.writeAt(7, "SFTP".bytes())?;
    var part = List<u8>();
    let n = await h.readAt(7, ref part, 4)?;
    print("readAt: {n} {strOf(part)}");
    var seq = List<u8>();
    while await h.read(ref seq, 5)? > 0 {}
    print("sequential reads: {strOf(seq).trim()} at {h.position()}");
    print("fstat size {(await h.stat()?).size}");
    await h.close()?;
    var ap = await f.openFile("data/hello.txt", sftp.WRITE | sftp.APPEND)?;
    await ap.write("more\n".bytes())?;
    await ap.close()?;
    print("appended: {(await f.readText("data/hello.txt")?).replace("\n", "|")}");

    // setstat: truncate and times
    await f.setstat("data/big.bin", sftp.Attrs.withSize(1000))?;
    await f.setstat("data/hello.txt", sftp.Attrs.withTimes(1000000000, 1234567890))?;
    let after = await f.stat("data/hello.txt")?;
    print("truncated to {(await f.stat("data/big.bin")?).size}, mtime {after.mtime}");

    // listings, renames
    await f.mkdir("data/sub")?;
    print("list: {names(await f.readDir("data")?)}");
    await f.rename("data/hello.txt", "data/greeting.txt")?;
    match await f.rename("data/greeting.txt", "data/empty") {
        Ok(v) => print("rename over a file went through"),
        Err(e) => print("rename over a file: {e.code() == sftp.FAILURE}"),
    }
    await f.posixRename("data/greeting.txt", "data/empty")?;
    print("after renames: {names(await f.readDir("data")?)}");
    print("exists: {await f.exists("data/empty")?} {await f.exists("data/greeting.txt")?}");

    // paths stay inside the served directory
    print("realpath: {await f.realpath("a/../b/./c")?} {await f.realpath("../../..")?} {await f.realpath(".")?}");
    print("escape: {(await f.exists("../../../../../../etc/hostname")?)}");

    // two whole-file reads at once on one session
    await f.write("data/one", pattern(700000, 2))?;
    await f.write("data/two", pattern(900000, 3))?;
    let t1 = spawn fetch(f, "data/one");
    let t2 = spawn fetch(f, "data/two");
    let r1 = await t1;
    let r2 = await t2;
    print("concurrent: {same(r1?, pattern(700000, 2))} {same(r2?, pattern(900000, 3))}");

    // errors
    match await f.stat("data/missing") {
        Ok(a) => print("a missing file has attributes"),
        Err(e) => print("missing: {e.message()} notFound {e.notFound()}"),
    }
    match await f.rmdir("data") {
        Ok(v) => print("removed a full directory"),
        Err(e) => print("rmdir full: failed"),
    }
    match await f.openFile("data/missing", sftp.READ) {
        Ok(x) => print("opened a missing file"),
        Err(e) => print("open missing: {e.notFound()}"),
    }

    // a read-only server
    let rch = await c.openSession()?;
    await rch.subsystem("sftp-ro")?;
    let ro = await sftp.openChannel(rch)?;
    print("read-only read: {(await ro.read("data/one")?).len()} bytes");
    match await ro.writeText("data/new", "x") {
        Ok(v) => print("read-only server took a write"),
        Err(e) => print("read-only write: {e.message()}"),
    }
    match await ro.remove("data/one") {
        Ok(v) => print("read-only server removed a file"),
        Err(e) => print("read-only remove: {e.code() == sftp.PERMISSION_DENIED}"),
    }
    await ro.close()?;

    // clean up through the server
    for e in await f.readDir("data")? {
        if e.attrs.isDir() { await f.rmdir("data/{e.name}")?; } else { await f.remove("data/{e.name}")?; }
    }
    await f.rmdir("data")?;
    print("left: [{names(await f.readDir("/")?)}]");
    // the served directory itself is "/"
    await f.rmdir("/")?;
    print("root removed {!fs.exists(ROOT)}");
    await f.close()?;
    c.close();
    server.cancel();
}

fn strOf(view List<u8> b) : str {
    var s = StrBuf.new();
    for x in b { ref s.writeByte(x); }
    ref s.take()
}
