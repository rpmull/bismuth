// desktop on macOS: ~/Library/Application Support.

fn sysConfigBase() : str { "{os.env("HOME") ?? "/tmp"}/Library/Application Support" }
