// std.os.unix file watching on Linux: inotify records decoded from bytes,
// the raw Inotify interface, and Watcher, on a directory of its own
// under /tmp.

import std.io.fs;
import std.os.unix;

@cname("rmdir") extern c fn c_rmdir(*u8 path) : i32;
@cname("rename") extern c fn c_rename(*u8 from, *u8 to) : i32;

fn le32(ref List<u8> b, int v) {
    ref b.push(u8.wrap(v));
    ref b.push(u8.wrap(v >> 8));
    ref b.push(u8.wrap(v >> 16));
    ref b.push(u8.wrap(v >> 24));
}

// record appends one struct inotify_event, its name padded to 16 bytes.
fn record(ref List<u8> b, int wd, int mask, int cookie, str name) {
    let padded = name.isEmpty() ? 0 : (name.len() / 16 + 1) * 16;
    le32(ref b, wd);
    le32(ref b, mask);
    le32(ref b, cookie);
    le32(ref b, padded);
    for i in 0..padded { ref b.push(i < name.len() ? name.byteAt(i) : u8(0)); }
}

fn show(view List<unix.Change> cs) {
    for c in cs { print("  {c.kind} {c.name == "" ? "." : c.name}{c.isDir ? " (dir)" : ""}"); }
}

fn main() {
    // ---- decoding
    var raw = List<u8>();
    record(ref raw, 1, unix.IN_CREATE, 0, "a.txt");
    record(ref raw, 1, unix.IN_MOVED_FROM, 77, "exactly16bytes!!");
    record(ref raw, 2, unix.IN_DELETE_SELF, 0, "");
    record(ref raw, -1, unix.IN_Q_OVERFLOW, 0, "");
    record(ref raw, 3, unix.IN_CREATE | unix.IN_ISDIR, 0, "sub");
    ref raw.push(9);    // a record cut short: ignored
    print("{raw.len()} bytes");
    for e in unix.parseInotifyEvents(raw) {
        print("wd {e.wd} mask {e.mask:hex} cookie {e.cookie} name \"{e.name}\" dir {e.has(unix.IN_ISDIR)}");
    }

    let dir = "/tmp/bismuth-watch-{unix.pid()}";
    fs.makeDir(dir).expect("mkdir");

    // ---- raw inotify
    var ino = unix.inotifyInit(true).expect("inotify_init1");
    let wd = ino.addWatch(dir, unix.IN_CREATE | unix.IN_DELETE | unix.IN_CLOSE_WRITE).expect("add_watch");
    print("first watch {wd}");
    print("nothing yet: {ino.read(0).expect("read").len()}");
    fs.write("{dir}/one", "1").expect("write");
    for e in ino.read(1000).expect("read") {
        print("wd {e.wd} create {e.has(unix.IN_CREATE)} close_write {e.has(unix.IN_CLOSE_WRITE)} name {e.name}");
    }
    ino.rmWatch(wd).expect("rm_watch");
    for e in ino.read(1000).expect("read") { print("after rm_watch: ignored {e.has(unix.IN_IGNORED)}"); }
    ref ino.close();

    // ---- Watcher
    var w = unix.watcher().expect("watcher");
    let id = (ref w.add(dir)).expect("add");
    let again = (ref w.add(dir)).expect("add again");
    print("same id again: {id == again}, paths {w.paths().len()}");
    check(w.fd() >= 0, "fd");
    print("idle: {(ref w.read(0)).expect("read").len()} changes");

    fs.write("{dir}/two", "2").expect("write");
    let file = "{dir}/two";
    print("write a new file:");
    show((ref w.read(1000)).expect("read"));

    fs.append(file, "more").expect("append");
    print("append:");
    show((ref w.read(1000)).expect("read"));

    fs.setExecutable(file).expect("chmod");
    print("chmod:");
    show((ref w.read(1000)).expect("read"));

    unsafe { c_rename(file.cstr(), "{dir}/three".cstr()); }
    print("rename:");
    let moved = (ref w.read(1000)).expect("read");
    show(moved);
    check(moved.all(c => c.path == dir && c.watch == id), "paths");

    fs.makeDir("{dir}/sub").expect("mkdir sub");
    print("mkdir:");
    show((ref w.read(1000)).expect("read"));

    // watching a file too: its own changes come with name ""
    let fid = (ref w.add("{dir}/three")).expect("add file");
    fs.write("{dir}/three", "x").expect("write");
    // two watches see it: the kernel's order between them is its own
    print("rewrite a watched file:");
    var lines = List<str>();
    for c in (ref w.read(1000)).expect("read") { ref lines.push("  {c.watch == fid ? "file" : "dir"} {c.kind} {c.name == "" ? "." : c.name}"); }
    ref lines.sort();
    for l in lines { print(l); }

    fs.remove("{dir}/three").expect("remove");
    fs.remove("{dir}/one").expect("remove");
    unsafe { c_rmdir("{dir}/sub".cstr()); }
    print("remove:");
    ref lines.clear();
    for c in (ref w.read(1000)).expect("read") {
        ref lines.push("  {c.watch == fid ? "file" : "dir"} {c.kind} {c.name == "" ? "." : c.name}{c.isDir ? " (dir)" : ""}");
    }
    ref lines.sort();
    for l in lines { print(l); }
    print("watching {w.paths().len()} path(s) once the file's watch is gone");

    (ref w.remove(id)).expect("remove watch");
    check((ref w.remove(id)).isErr(), "remove twice");
    var w2 = unix.watcher().expect("watcher");
    match ref w2.add("/no/such/dir") {
        Ok(_) => check(false, "missing path"),
        Err(e) => print("{e}"),
    }
    ref w2.close();
    ref w.close();
    unsafe { c_rmdir(dir.cstr()); }
    print("done");
}

fn check(bool ok, str what) {
    if !ok { print("FAILED: {what}"); }
}
