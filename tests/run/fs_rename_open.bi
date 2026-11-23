// fs.rename replaces a file that is open for reading, and a file being
// read can be renamed or removed: on Windows fs opens files sharing
// delete and renames by handle with POSIX semantics, as Rust's std does
// (#421). It works in fs_rename_open.tmp beside itself.
import std.io.fs;

const T = "fs_rename_open.tmp";

fn main() : void ! fs.IoError {
    if fs.exists(T) { fs.removeAll(T)?; }
    fs.makeDirAll(T)?;

    // a save by temporary file and rename while a reader has the record open
    fs.write("{T}/record", "old")?;
    var reader = fs.open("{T}/record")?;
    fs.write("{T}/record.tmp", "new")?;
    fs.rename("{T}/record.tmp", "{T}/record")?;
    print("rename over an open file: {fs.readText("{T}/record")?}, temp gone {!fs.exists("{T}/record.tmp")}");
    print("the open reader still reads: {ref reader.readAll()?}");
    ref reader.close();

    // renaming and removing the file a reader has open
    var held = fs.open("{T}/record")?;
    fs.rename("{T}/record", "{T}/moved")?;
    print("rename of an open file: moved {fs.readText("{T}/moved")?}, old name gone {!fs.exists("{T}/record")}");
    fs.remove("{T}/moved")?;
    print("remove of an open file: gone {!fs.exists("{T}/moved")}, reader reads {ref held.readAll()?}");
    ref held.close();

    // the open modes keep their meaning
    fs.write("{T}/m", "abc")?;
    fs.append("{T}/m", "def")?;
    var rw = fs.open("{T}/m", .readWrite)?;
    print("readWrite keeps: {ref rw.readAll()?}");
    ref rw.close();
    var w = fs.open("{T}/m", .write)?;
    ref w.write("x")?;
    ref w.close();
    print("write empties: {fs.readText("{T}/m")?}");
    var a = fs.open("{T}/m", .append)?;
    ref a.write("yz")?;
    ref a.close();
    print("append adds: {fs.readText("{T}/m")?}");

    // a directory renames over nothing, and back
    fs.makeDirAll("{T}/d1/sub")?;
    fs.rename("{T}/d1", "{T}/d2")?;
    print("rename a directory: {fs.exists("{T}/d2/sub")} {!fs.exists("{T}/d1")}");

    fs.removeAll(T)?;
}
