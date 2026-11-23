// fs.File writes bytes (#366): writeBytes takes a List<u8> and
// writeSlice a part of one, with no str made of them first; write still
// takes text, and all three go at the file's position. It works in
// fs_file_bytes.tmp beside itself.
import std.io.fs;

const T = "fs_file_bytes.tmp";

fn main() : void ! fs.IoError {
    var data = List<u8>();
    for i in 0..300000 { ref data.push(u8.wrap(i * 31 + 7)); }
    var f = fs.open(T, .write)?;
    ref f.write("head:")?;
    ref f.writeBytes(data)?;
    ref f.writeSlice(data.asSlice().sub(0, 3))?;
    let List<u8> zeros = [0, 255, 0];
    ref f.writeBytes(zeros)?;
    ref f.writeBytes(List<u8>())?;
    ref f.close();
    let back = fs.read(T)?;
    print("size {back.len} (5 + {data.len} + 3 + 3)");
    var same = true;
    for i in 0..data.len {
        if back[5 + i] != data[i] { same = false; }
    }
    let text = fs.readText(T)?;
    print("head {text.sub(0, 5)} bytes same {same}");
    let tail = back.asSlice().sub(back.len - 6, back.len).toList();
    print("tail {tail}");
    var a = fs.open(T, .append)?;
    ref a.writeBytes("!".bytes())?;
    ref a.close();
    let info = fs.stat(T)?;
    print("appended, size {info.size}");
    var r = fs.open(T, .read)?;
    match ref r.writeBytes(data) {
        Ok(v) => print("writeBytes on a file open for reading: wrote"),
        Err(e) => print("writeBytes on a file open for reading: failed"),
    }
    ref r.close();
    fs.remove(T)?;
}
