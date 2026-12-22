// File.sync and fs.syncDir on OSMX reach the disk: each of FILES files
// written and synced adds a flush to the disk's count (/proc/diskstats,
// field 16 of its line), and so does the sync of a directory with a new name
// in it. A sync of a closed file fails.
// Run in an OSMX guest (built with --target osmx) with a disk at /disk.
// Prints FILESYNC PASS at the end.
import std.io.fs;
import std.os;

const FILES = 20;

// the flushes every disk has done; -1 when there are no counts
fn flushes() : int {
    var n = -1;
    for line in fs.readText("/proc/diskstats").or("").lines() {
        let f = line.split(" ").filter(x => x != "");
        if f.len() < 19 { continue; }
        n = max(n, 0) + f[18].parseInt().or(0);
    }
    n
}

fn main() {
    let dir = "/disk/filesync-test";
    let before = flushes();
    assert(before >= 0, "no flush counts in /proc/diskstats");
    fs.makeDirAll(dir).expect("makeDir");
    let t0 = core.nowNanos();
    for i in 0..FILES {
        var f = fs.open("{dir}/f{i}", .write).expect("open");
        (ref f.write("row {i} {"x".repeat(5000)}")).expect("write");
        (ref f.sync()).expect("sync");
        ref f.close();
    }
    let ns = (core.nowNanos() - t0) / FILES;
    let synced = flushes();
    // a new name is the directory's to write
    fs.rename("{dir}/f1", "{dir}/renamed").expect("rename");
    fs.syncDir(dir).expect("syncDir");
    let after = flushes();
    print("{FILES} files synced: {synced - before} flushes, {ns / 1000} us a file; the directory: {after - synced}");
    assert(synced - before >= FILES, "a sync that did not reach the disk");
    assert(after > synced, "a directory's sync that did not reach the disk");
    var g = fs.open("{dir}/f0", .read).expect("open");
    assert((ref g.readAll()).expect("read").len() > 5000, "the file reads back");
    ref g.close();
    assert((ref g.sync()).isErr(), "a closed file synced");
    assert(fs.syncDir("{dir}/none").isErr(), "no such directory");
    fs.removeAll(dir).expect("removeAll");
    // init's own files, in memory, have nothing to write
    var m = fs.open("/tmp/filesync", .write).expect("open tmp");
    (ref m.write("x")).expect("write tmp");
    (ref m.sync()).expect("sync tmp");
    ref m.close();
    print("FILESYNC PASS");
}
