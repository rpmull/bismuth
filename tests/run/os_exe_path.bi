// std.os.exePath, currentDir and setCurrentDir (#495): the executable is
// this test's own (bic run builds it as os_exe_path, os_exe_path.exe on
// Windows) and exists; the working directory is tests/run, where the
// test is run; changing it to a subdirectory and back is seen by
// relative paths, and a missing directory is an error.
import std.io.fs;
import std.os;

fn isAbsolute(view str p) : bool {
    if os.IS_WINDOWS {
        return p.startsWith("\\\\") || (p.len() > 2 && p.byteAt(1) == 58 && (p.byteAt(2) == 92 || p.byteAt(2) == 47));
    }
    p.startsWith("/")
}

fn baseName(view str p) : str {
    var i = p.len() - 1;
    while i >= 0 {
        let c = p.byteAt(i);
        if c == 47 || (os.IS_WINDOWS && c == 92) { return p.sub(i + 1, p.len()); }
        i -= 1;
    }
    p
}

fn main() {
    let exe = os.exePath().expect("exePath");
    assert(isAbsolute(exe), "exePath is absolute: {exe}");
    assert(baseName(exe) == (os.IS_WINDOWS ? "os_exe_path.exe" : "os_exe_path"), "exePath names this program: {exe}");
    assert(fs.exists(exe) && !fs.isDirPath(exe), "exePath exists: {exe}");
    print("exePath: absolute, names this program, exists");

    let sep = os.IS_WINDOWS ? "\\" : "/";
    let cwd = os.currentDir().expect("currentDir");
    assert(isAbsolute(cwd), "currentDir is absolute: {cwd}");
    assert(fs.exists("{cwd}{sep}os_exe_path.bi"), "currentDir is the test's folder: {cwd}");
    assert(fs.realPath(cwd).expect("realPath(cwd)") == fs.realPath(".").expect("realPath(.)"), "currentDir is where . is");
    print("currentDir: absolute, the folder the test runs in");

    os.setCurrentDir("testdata").expect("setCurrentDir(testdata)");
    let sub = os.currentDir().expect("currentDir in testdata");
    assert(baseName(sub) == "testdata", "currentDir follows setCurrentDir: {sub}");
    assert(fs.exists("include_str.txt"), "relative paths resolve in the new folder");
    os.setCurrentDir("..").expect("setCurrentDir(..)");
    assert(os.currentDir().expect("currentDir back") == cwd, "back where it started");
    assert(fs.exists("os_exe_path.bi"), "relative paths resolve back in tests/run");
    print("setCurrentDir: into testdata and back");

    match os.setCurrentDir("no-such-folder-495") {
        Ok => assert(false, "a missing folder is an error"),
        Err(e) => match e {
            NotFound(p) => print("missing folder: NotFound({p})"),
            _ => print("missing folder: {e}"),
        },
    }
    assert(os.currentDir().expect("currentDir after the error") == cwd, "a failed change keeps the folder");
}
