// std.io.fs's calls on paths, the same on every OS: stat, makeDirAll,
// createNew, sync, rename over a file, setTimes, chmod's write bit,
// realPath, removeDir and removeAll (read-only entries too), syncDir, and
// a name outside ASCII (the wide calls on Windows). It works in
// fs_calls.tmp beside itself.
import std.io.fs;

const T = "fs_calls.tmp";

fn kind(view fs.FileInfo fi) : str {
    match fi.kind {
        file => "file",
        dir => "dir",
        symlink => "symlink",
        other => "other",
    }
}

fn err(view fs.IoError e) : str {
    match e {
        NotFound(p) => "NotFound",
        PermissionDenied(p) => "PermissionDenied",
        Exists(p) => "Exists",
        Other(m) => "Other",
    }
}

fn main() : void ! fs.IoError {
    if fs.exists(T) { fs.removeAll(T)?; }

    // directories
    fs.makeDirAll("{T}/a/b/c")?;
    fs.makeDirAll("{T}/a/b/c")?;
    print("makeDirAll twice: {kind(fs.stat("{T}/a/b/c")?)}");
    fs.write("{T}/a/file", "hello")?;
    match fs.makeDirAll("{T}/a/file/x") {
        Ok(v) => print("makeDirAll through a file: made"),
        Err(e) => print("makeDirAll through a file: refused"),
    }
    match fs.makeDir("{T}/a") {
        Ok(v) => print("makeDir again: made"),
        Err(e) => print("makeDir again: {err(e)}"),
    }

    // stat
    let fi = fs.stat("{T}/a/file")?;
    print("stat: {kind(fi)} size {fi.size} links {fi.nlink} inode set {fi.inode != 0} recent {fi.mtimeNanos > 1600000000 * 1000000000}");
    print("lstat of a file: {kind(fs.lstat("{T}/a/file")?)}; isFile {fi.isFile()} isDir {fi.isDir()}");
    match fs.stat("{T}/missing") {
        Ok(v) => print("stat missing: found"),
        Err(e) => print("stat missing: {err(e)}"),
    }

    // createNew, sync
    var f = fs.open("{T}/new", .createNew)?;
    ref f.write("one")?;
    ref f.sync()?;
    ref f.close();
    match fs.open("{T}/new", .createNew) {
        Ok(v) => print("createNew on a file: opened"),
        Err(e) => print("createNew on a file: {err(e)}"),
    }

    // rename replaces a file
    fs.write("{T}/target", "old")?;
    fs.rename("{T}/new", "{T}/target")?;
    print("rename over a file: {fs.readText("{T}/target")?}, source gone {!fs.exists("{T}/new")}");
    match fs.rename("{T}/new", "{T}/x") {
        Ok(v) => print("rename missing: done"),
        Err(e) => print("rename missing: {err(e)}"),
    }

    // times
    let at = 1600000000 * 1000000000 + 250000000;
    let mt = 1700000000 * 1000000000 + 500000000;
    fs.setTimes("{T}/target", at, mt)?;
    let ti = fs.stat("{T}/target")?;
    print("setTimes: mtime {ti.mtimeNanos == mt} atime {ti.atimeNanos == at}");

    // the owner's write bit
    fs.chmod("{T}/target", 292)?;
    let ro = fs.stat("{T}/target")?;
    fs.chmod("{T}/target", 420)?;
    let rw = fs.stat("{T}/target")?;
    print("chmod: read-only {(ro.mode & 128) == 0}, writable again {(rw.mode & 128) != 0}");

    // realPath
    let real = fs.realPath("{T}/a/b/../b/./c")?;
    let direct = fs.realPath("{T}/a/b/c")?;
    let absolute = real.startsWith("/") || (real.len > 2 && real.byteAt(1) == 58);
    print("realPath: same as the direct path {real == direct}, absolute {absolute}, ends in c {real.endsWith("c")}");
    match fs.realPath("{T}/nowhere") {
        Ok(v) => print("realPath missing: {v}"),
        Err(e) => print("realPath missing: {err(e)}"),
    }

    // a name outside ASCII
    let name = "{T}/ünïcödé €.txt";
    fs.write(name, "wide")?;
    print("unicode name: {fs.readText(name)?}, listed {(fs.listDir(T)?).contains("ünïcödé €.txt")}, size {(fs.stat(name)?).size}");

    // removing
    match fs.removeDir("{T}/a") {
        Ok(v) => print("removeDir non-empty: removed"),
        Err(e) => print("removeDir non-empty: refused"),
    }
    fs.removeDir("{T}/a/b/c")?;
    print("removeDir empty: gone {!fs.exists("{T}/a/b/c")}");
    fs.syncDir(T)?;
    print("listing: {fs.listDir(T)?}");
    // removeAll takes read-only files and directories too, as git leaves
    // its objects (Windows refuses to delete them as they are)
    fs.write("{T}/a/locked", "x")?;
    fs.chmod("{T}/a/locked", 292)?;
    fs.makeDir("{T}/a/lockeddir")?;
    fs.chmod("{T}/a/lockeddir", 365)?;
    fs.removeAll(T)?;
    print("removeAll: gone {!fs.exists(T)}");
    match fs.removeAll(T) {
        Ok(v) => print("removeAll missing: done"),
        Err(e) => print("removeAll missing: {err(e)}"),
    }
}
