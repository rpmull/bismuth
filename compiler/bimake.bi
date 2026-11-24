// bimake: the Bismuth build tool, a CMake for bic, as a program of its
// own: `bimake` is `bic make`. mbimake/make.bi is the command and
// docs/bimake.md its manual.

import mbimake.make;
import std.os;

fn main() {
    let args = os.args();
    var rest = List<str>();
    var i = 1;
    while i < args.len() {
        ref rest.push(args[i]);
        i += 1;
    }
    let rc = make.bimakeMain(rest);
    core.flushStdout();
    os.exit(rc);
}
