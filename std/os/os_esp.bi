// os on the ESP32 chips: one program, its environment only what it sets
// itself.

import std.io.fs;

// OS is the operating system the program was built for (see os.bi).
const OS = "esp32";

struct EspEnv {
    bool loaded;
    List<str> keys;
    List<str> vals;
}

fn espEnv() : *EspEnv unsafe {
    let s = core.static<EspEnv>("os.esp.env");
    if !s[0].loaded {
        s[0].loaded = true;
        s[0].keys = List<str>();
        s[0].vals = List<str>();
    }
    s
}

fn sysPid() : int { 1 }
fn sysHostname() : str { core.ESP_CHIP }

fn sysEnv(view str name) : str? unsafe {
    let s = espEnv();
    for i in 0..s[0].keys.len() {
        if s[0].keys[i] == name { return s[0].vals[i]; }
    }
    null
}

fn sysSetEnv(view str name, view str value) : bool unsafe {
    let s = espEnv();
    for i in 0..s[0].keys.len() {
        if s[0].keys[i] == name {
            s[0].vals[i] = "{value}";
            return true;
        }
    }
    ref s[0].keys.push("{name}");
    ref s[0].vals.push("{value}");
    true
}

fn sysUnsetEnv(view str name) : bool unsafe {
    let s = espEnv();
    for i in 0..s[0].keys.len() {
        if s[0].keys[i] == name {
            ref s[0].keys.remove(i);
            ref s[0].vals.remove(i);
            return true;
        }
    }
    true
}

fn sysEnvVars() : List<(str, str)> unsafe {
    let s = espEnv();
    var out = List<(str, str)>();
    for i in 0..s[0].keys.len() { ref out.push((s[0].keys[i], s[0].vals[i])); }
    out
}

// there is no working directory: a path is from the root
fn sysCurrentDir() : str ! fs.IoError { "/" }
fn sysSetCurrentDir(view str path) : void ! fs.IoError {
    if path != "/" { return fs.IoError.Other("{path}: an ESP32 has no working directory"); }
}

fn sysExePath() : str ! fs.IoError { return fs.IoError.NotFound("an ESP32's program is no file"); }

fn sysMemStats() : MemStats unsafe {
    let (total, used, high, _) = core.espHeapInfo();
    MemStats { resident: used, peakResident: high, cHeapInUse: used, cHeapMapped: total }
}
