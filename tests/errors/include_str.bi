// error: core.includeStr: cannot read
// error: core.includeStr needs a string literal path
// error: core.includeStr: include_str.bin is not UTF-8 text
fn main() {
    let a = core.includeStr("no_such_file.txt");
    let p = "include_str.bi";
    let b = core.includeStr(p);
    let c = core.includeStr("include_str.bin");
}
