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
    fs.setExecutable("{path}").isOk()
}
