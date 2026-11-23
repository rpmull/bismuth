// desktop on Windows: %APPDATA% and finding programs.

import std.os.windows;

@link("kernel32") extern c fn GetFileAttributesW(*u16 path) : u32;

const SEP = "\\";

fn sysConfigBase() : str {
    let a = os.env("APPDATA") ?? "";
    if !a.isEmpty() { return a; }
    windows.knownFolder(.RoamingAppData).or("{os.env("USERPROFILE") ?? "C:"}\\AppData\\Roaming")
}

// sysIsFile: a file (not a folder) that exists
fn sysIsFile(view str path) : bool unsafe {
    let w = windows.wide(path);
    let a = GetFileAttributesW(w.asSlice().data());
    a != u32.max && (a & 16) == 0
}
