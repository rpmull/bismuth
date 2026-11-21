import mir.parse;
import mir.print as irp;
import std.io.fs;
import std.os;
fn main() {
    let args = os.args();
    let m = parse.parseModule(fs.readText(args[1]).or(""));
    print(irp.moduleString(m));
}
