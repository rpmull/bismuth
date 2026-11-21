// compat: what the self-hosted compiler needs from std that the released
// bic it bootstraps from (stage 0) may not have yet. Once a release has
// it, the call sites go back to std.

import std.io.fs;
import std.os;
import std.os.process;

// setExecutable is std.io.fs.setExecutable (mode 0755; nothing on
// Windows), done with chmod(1) since older std lacks it.
fn setExecutable(view str path) : bool {
    if (os.env("OS") ?? "") == "Windows_NT" { return true; }
    var argv = List<str>();
    ref argv.push("chmod");
    ref argv.push("755");
    ref argv.push("{path}");
    match process.run(argv) {
        Ok(o) => o.status.success(),
        Err(_) => false,
    }
}
