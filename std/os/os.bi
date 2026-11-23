// os: process arguments, environment and exit.

// pid and hostname come from os_unix.bi / os_windows.bi.

// OS and ARCH are the target the program was built for (bic's --target and
// --arch), as constants, in the names Rust's std::env::consts and uname
// use: OS is "linux", "windows" or "macos" (os_linux.bi, os_windows.bi,
// os_darwin.bi), ARCH "x86_64" or "aarch64" (os_amd64.bi, os_arm64.bi).
// IS_WINDOWS and IS_UNIX test OS.
const IS_WINDOWS = OS == "windows";
const IS_UNIX = OS != "windows";

// args returns the command-line arguments, starting with the program path.
fn args() : List<str> unsafe {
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
fn env(str name) : str? { sysEnv(name) }

// setEnv sets an environment variable for this process and the programs
// it starts, replacing its value; false when the name is empty or holds
// "=" or a NUL. Like C's setenv, not safe while other threads read the
// environment.
fn setEnv(str name, str value) : bool {
    if !envName(name) || value.contains("\0") { return false; }
    sysSetEnv(name, value)
}

// unsetEnv removes an environment variable (an unset one is no error).
fn unsetEnv(str name) : bool {
    if !envName(name) { return false; }
    sysUnsetEnv(name)
}

// envVars returns the whole environment as (name, value) pairs, in the
// order the process keeps it.
fn envVars() : List<(str, str)> { sysEnvVars() }

fn envName(view str name) : bool { name.len > 0 && !name.contains("=") && !name.contains("\0") }

// splitEnv splits one "NAME=value" entry; on Windows a name may start with
// "=" (a drive's directory, "=C:=C:\\dir"), so the first "=" after the first
// byte ends it.
fn splitEnv(view str entry) : (str, str) {
    let eq = entry.find("=", 1) ?? entry.len;
    (entry.sub(0, eq), eq < entry.len ? entry.sub(eq + 1, entry.len) : "")
}

fn exit(int code) : never {
    core.flushStdout();
    core.exit(i32.wrap(code));
}

fn pid() : int { sysPid() }

fn hostname() : str { sysHostname() }

fn cpuCount() : int { core.cpuCount() }

// setWorkers sets how many worker threads the task scheduler (spawn,
// await) and the parallel-for pool each start, instead of one per core
// (the BISMUTH_WORKERS environment variable does the same). Call it
// before the first spawn, await or parallel for; false when n < 1 or they
// have already started. Blocked tasks still get threads of their own
// beyond this count. Each worker keeps its own allocator heap, so a mostly
// idle server uses less memory with fewer.
fn setWorkers(int n) : bool { unsafe { core.setWorkers(n) } }
