// os on Linux and macOS.

extern c fn getpid() : i32;
extern c fn gethostname(*u8 buf, int n) : i32;
@cname("setenv") extern c fn c_setenv(*u8 name, *u8 value, i32 overwrite) : i32;
@cname("unsetenv") extern c fn c_unsetenv(*u8 name) : i32;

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
