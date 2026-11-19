// A std module is used through an import of its namespace.
fn main() {
    let b = fs.exists("x");   // error: undefined: fs (the standard library's is std.io.fs: import std.io.fs;)
}
