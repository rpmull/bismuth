// desktop on Linux: XDG folders.

fn sysConfigBase() : str {
    let x = os.env("XDG_CONFIG_HOME") ?? "";
    if x.startsWith("/") { return x; }
    "{os.env("HOME") ?? "/tmp"}/.config"
}
