// Writes out.zip and out.tar.gz with std's writers into the directory given,
// and the same files under src/ there, for check-tools.sh to test with the
// unzip and tar tools.
import std.os;
import std.io.fs;
import std.io.archive.zip;
import std.io.archive.tar;

struct File {
    str name;
    List<u8> data;
}

fn main() : void ! fs.IoError {
    let dir = os.args()[1];
    let List<File> files = [
        File { name: "hello.txt", data: "hello from std\n".bytes() },
        File { name: "empty.txt", data: List<u8>() },
        File { name: "dir/big.txt", data: "a line that repeats\n".repeat(100000).bytes() },
        File { name: "dir/ünï €.txt", data: "a UTF-8 name\n".bytes() },
        File { name: "dir/{"p".repeat(60)}/{"q".repeat(50)}.txt", data: "a long path\n".bytes() },
        File { name: "dir/{"x".repeat(120)}.txt", data: "one long part\n".bytes() },
    ];
    var z = zip.Writer.new();
    var t = tar.Writer.new();
    z.mtime = 1700000000;
    t.mtime = 1700000000;
    ref z.addDir("dir");
    ref t.addDir("dir");
    ref z.addDir("dir/{"p".repeat(60)}");
    ref t.addDir("dir/{"p".repeat(60)}");
    for i, f in files {
        ref z.add(f.name, f.data, i % 2 == 0 ? zip.Method.Deflate : zip.Method.Stored);
        ref t.add(f.name, f.data, 0o644);
        fs.makeDirAll("{dir}/src/dir/{"p".repeat(60)}")?;
        fs.writeBytes("{dir}/src/{f.name}", f.data)?;
    }
    ref z.addSymlink("link", "hello.txt");
    ref t.addSymlink("link", "hello.txt");
    fs.writeBytes("{dir}/out.zip", ref z.finish())?;
    fs.writeBytes("{dir}/out.tar.gz", ref t.finishGz())?;
}
