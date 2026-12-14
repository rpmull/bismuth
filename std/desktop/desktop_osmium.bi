// desktop on Osmium OS: config under /disk/osmx (or ~/.config), POSIX-style paths.

import std.io.fs;

const SEP = "/";

fn sysConfigBase() : str {
    let x = os.env("XDG_CONFIG_HOME") ?? "";
    if x.startsWith("/") { return x; }
    if fs.exists("/disk/osmx") { return "/disk/osmx"; }
    "{os.env("HOME") ?? "/tmp"}/.config"
}

fn sysIsFile(view str path) : bool {
    match fs.stat(path) {
        Ok(st) => !st.isDir(),
        Err(_) => false,
    }
}
