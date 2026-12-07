// std.os's target constants (#366): OS and ARCH name what the program was
// built for, as Rust's std::env::consts and uname name it, and IS_WINDOWS
// and IS_UNIX test OS. The output is the same on every target: each
// constant is checked against the system the program runs on.
import std.os;
import std.io.fs;

// a constant made from them is a constant too
const EXE_SUFFIX = os.IS_WINDOWS ? ".exe" : "";

fn runningOS() : str {
    // a web build (wasm32) runs nowhere else
    if os.ARCH == "wasm32" { return "web"; }
    if (os.env("OS") ?? "") == "Windows_NT" { return "windows"; }
    if fs.exists("/System/Library/CoreServices") { return "macos"; }
    "linux"
}

fn main() {
    let known = os.OS == "linux" || os.OS == "windows" || os.OS == "macos" || os.OS == "web";
    print("OS is one of linux, windows, macos, web: {known}");
    print("OS is the system this runs on: {os.OS == runningOS()}");
    print("IS_WINDOWS and IS_UNIX agree with OS: {os.IS_WINDOWS == (os.OS == "windows") && os.IS_UNIX == !os.IS_WINDOWS}");
    print("ARCH is one of x86_64, aarch64, wasm32: {os.ARCH == "x86_64" || os.ARCH == "aarch64" || os.ARCH == "wasm32"}");
    // core.cpuid is 0 off x86-64, and leaf 0 (the highest leaf) at least 1
    // on every x86-64 CPU
    print("ARCH is the CPU the code was built for: {(os.ARCH != "x86_64") == (core.cpuid(0, 0, 0) == 0)}");
    let suffix = match os.OS {
        "windows" => ".exe",
        _ => "",
    };
    print("a constant made from them: {EXE_SUFFIX == suffix}");
}
