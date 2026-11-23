// desktop on Windows: %APPDATA%, GetModuleFileNameW and
// GetCurrentDirectoryW.

import std.io.fs;
import std.os.windows;

@link("kernel32") extern c fn GetModuleFileNameW(*u8 module, *u16 buf, u32 size) : u32;
@link("kernel32") extern c fn GetCurrentDirectoryW(u32 size, *u16 buf) : u32;
@link("kernel32") extern c fn GetFileAttributesW(*u16 path) : u32;

const SEP = "\\";

fn sysConfigBase() : str {
    let a = os.env("APPDATA") ?? "";
    if !a.isEmpty() { return a; }
    windows.knownFolder(.RoamingAppData).or("{os.env("USERPROFILE") ?? "C:"}\\AppData\\Roaming")
}

fn sysExePath() : str unsafe {
    let buf = mem.alloc<u16>(32768);
    defer mem.free(buf);
    let n = int(GetModuleFileNameW(mem.null<u8>(), buf, 32768));
    n == 0 ? "" : windows.fromWide(buf, n)
}

fn sysCurrentDir() : str unsafe {
    let buf = mem.alloc<u16>(32768);
    defer mem.free(buf);
    let n = int(GetCurrentDirectoryW(32768, buf));
    n == 0 || n >= 32768 ? "" : windows.fromWide(buf, n)
}

// sysIsFile: a file (not a folder) that exists
fn sysIsFile(view str path) : bool unsafe {
    let w = windows.wide(path);
    let a = GetFileAttributesW(w.asSlice().data());
    a != u32.max && (a & 16) == 0
}
