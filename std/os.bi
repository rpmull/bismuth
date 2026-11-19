// os: process arguments, environment and exit.

// pid and hostname come from os_unix.bi / os_windows.bi.

// args returns the command-line arguments, starting with the program path.
fn args() : List<str> -> unsafe {
    let st = core.rtState();
    let argc = st[0];
    let argv = mem.cast<*u8>(core.bitcast<*u8>(st[1]));
    var out = List<str>.withCapacity(argc);
    var i = 0;
    while i < argc {
        let p = argv[i];
        ref out.push(core.strFromBytes(p, core.strlen(p)));
        i += 1;
    }
    out
}

// env returns an environment variable, or null when unset.
fn env(str name) : str? -> unsafe {
    let p = core.getenv(name.cstr());
    if mem.isNull(p) { return null; }
    core.strFromBytes(p, core.strlen(p))
}

fn exit(int code) : never -> {
    core.flushStdout();
    core.exit(i32.wrap(code));
}

fn pid() : int -> sysPid();

fn hostname() : str -> sysHostname();

fn cpuCount() : int -> core.cpuCount();
