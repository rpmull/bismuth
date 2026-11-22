// std.io.fs with symbolic links, on Linux (Windows needs Developer Mode to
// make them): symlink and readLink, lstat against stat, removeAll that
// removes a link without following it, and chown keeping the ids (-1).
import std.io.fs;

const T = "fs_links_linux.tmp";

fn kind(view fs.FileInfo fi) : str {
    match fi.kind {
        file => "file",
        dir => "dir",
        symlink => "symlink",
        other => "other",
    }
}

fn main() : void ! fs.IoError {
    if fs.exists(T) { fs.removeAll(T)?; }
    fs.makeDirAll("{T}/keep")?;
    fs.write("{T}/keep/data", "kept")?;
    fs.makeDir("{T}/gone")?;
    fs.symlink("../keep", "{T}/gone/to-keep")?;
    fs.symlink("data", "{T}/keep/alias")?;
    print("readLink: {fs.readLink("{T}/gone/to-keep")?} and {fs.readLink("{T}/keep/alias")?}");
    print("lstat: {kind(fs.lstat("{T}/gone/to-keep")?)}, stat: {kind(fs.stat("{T}/gone/to-keep")?)}");
    print("through the link: {fs.readText("{T}/keep/alias")?}; same file {(fs.stat("{T}/keep/alias")?).inode == (fs.stat("{T}/keep/data")?).inode}");
    print("realPath through links ends in keep/data: {(fs.realPath("{T}/gone/to-keep/alias")?).endsWith("/keep/data")}");
    match fs.readLink("{T}/keep/data") {
        Ok(v) => print("readLink of a file: {v}"),
        Err(e) => print("readLink of a file: refused"),
    }
    fs.removeAll("{T}/gone")?;
    print("removeAll left the target: {fs.readText("{T}/keep/data")?}");
    let before = fs.stat("{T}/keep/data")?;
    fs.chown("{T}/keep/data", -1, -1)?;
    let after = fs.stat("{T}/keep/data")?;
    print("chown -1 -1 keeps the ids: {before.uid == after.uid && before.gid == after.gid}");
    fs.remove("{T}/keep/alias")?;
    print("remove a link: target still there {fs.exists("{T}/keep/data")}");
    fs.removeAll(T)?;
    print("done: {!fs.exists(T)}");
}
