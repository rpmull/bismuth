// os on Linux and macOS.

import std.io.fs;

extern c fn getpid() : i32;
extern c fn gethostname(*u8 buf, int n) : i32;
@cname("setenv") extern c fn c_setenv(*u8 name, *u8 value, i32 overwrite) : i32;
@cname("unsetenv") extern c fn c_unsetenv(*u8 name) : i32;
@cname("getcwd") extern c fn c_getcwd(*u8 buf, u64 size) : *u8;
@cname("chdir") extern c fn c_chdir(*u8 path) : i32;

@cname("getrusage") extern c fn c_getrusage(i32 who, *u8 usage) : i32;

// maxRss is getrusage(RUSAGE_SELF)'s ru_maxrss, after the two timevals;
// kilobytes on Linux, bytes on macOS.
fn maxRss() : int unsafe {
    var [18]int ru;
    if c_getrusage(0, mem.cast<u8>(mem.addr(ru))) != 0 { return -1; }
    ru[4]
}

fn sysPid() : int { int(getpid()) }

fn sysHostname() : str unsafe {
    var [256]u8 buf;
    let p = mem.cast<u8>(mem.addr(buf));
    gethostname(p, 255);
    core.strFromBytes(p, core.strlen(p))
}

fn sysEnv(view str name) : str? unsafe {
    let p = core.getenv(name.cstr());
    if mem.isNull(p) { return null; }
    core.strFromBytes(p, core.strlen(p))
}

fn sysSetEnv(view str name, view str value) : bool unsafe { c_setenv(name.cstr(), value.cstr(), 1) == 0 }

fn sysUnsetEnv(view str name) : bool unsafe { c_unsetenv(name.cstr()) == 0 }

// sysEnvVars reads environ (the C array of "NAME=value" strings; where it
// is comes from os_linux.bi and os_darwin.bi).
fn sysEnvVars() : List<(str, str)> unsafe {
    var List<(str, str)> out = [];
    let env = environ();
    if mem.isNull(env) { return out; }
    var i = 0;
    while !mem.isNull(env[i]) {
        let p = env[i];
        ref out.push(splitEnv(core.strFromBytes(p, core.strlen(p))));
        i += 1;
    }
    out
}

// sysCurrentDir is getcwd, into a buffer that grows while it is too
// small (ERANGE).
fn sysCurrentDir() : str ! fs.IoError unsafe {
    var cap = 512;
    loop {
        let buf = core.malloc(cap);
        if !mem.isNull(c_getcwd(buf, u64(cap))) {
            let s = core.strFromBytes(buf, core.strlen(buf));
            core.free(buf);
            return s;
        }
        let e = fs.errnoValue();
        if e != 34 {
            let err = fs.ioError(".");
            core.free(buf);
            return err;
        }
        core.free(buf);
        cap *= 2;
    }
}

fn sysSetCurrentDir(view str path) : void ! fs.IoError unsafe {
    if c_chdir(path.cstr()) != 0 { return fs.ioError(path); }
}
