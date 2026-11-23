// desktop on Linux: XDG folders and /proc/self/exe.

import std.io.fs;

fn sysConfigBase() : str {
    let x = os.env("XDG_CONFIG_HOME") ?? "";
    if x.startsWith("/") { return x; }
    "{os.env("HOME") ?? "/tmp"}/.config"
}

fn sysExePath() : str { fs.readLink("/proc/self/exe").or("") }
