// fs.File.seek and position: reads and writes go on from where seek puts
// the file's position (a chunk read out of a big file without reading the
// rest). It works in fs_file_seek.tmp beside itself.
import std.io.fs;

const T = "fs_file_seek.tmp";

fn main() : void ! fs.IoError {
    var data = List<u8>();
    for i in 0..1000 { ref data.push(u8.wrap(i)); }
    fs.writeBytes(T, data)?;
    var f = fs.open(T, .read)?;
    print("start {ref f.position()?}");
    print("seek {ref f.seek(600)?}");
    var buf = List<u8>();
    let n = ref f.read(ref buf, 4)?;
    print("read {n}: {buf}, now at {ref f.position()?}");
    let _ = ref f.seek(0)?;
    ref buf.clear();
    let _ = ref f.read(ref buf, 2)?;
    print("back at the start: {buf}");
    ref f.close();
    var w = fs.open(T, .readWrite)?;
    let _ = ref w.seek(10)?;
    let List<u8> patch = [9, 9];
    ref w.writeBytes(patch)?;
    ref w.close();
    let back = fs.read(T)?;
    print("patched {back[9]} {back[10]} {back[11]} {back[12]}, size {back.len}");
    fs.remove(T)?;
}
