// os: process arguments, environment and exit.

// pid, hostname, currentDir and setCurrentDir come from os_unix.bi /
// os_windows.bi, exePath from os_linux.bi, os_darwin.bi and
// os_windows.bi.

import std.io.fs;

// OS and ARCH are the target the program was built for (bic's --target and
// --arch), as constants, in the names Rust's std::env::consts and uname
// use: OS is "linux", "windows", "macos" or "web" (os_linux.bi, os_windows.bi,
// os_darwin.bi, os_web.bi), ARCH "x86_64", "aarch64" or "wasm32" (os_amd64.bi,
// os_arm64.bi, os_wasm32.bi).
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
    // an ESP32's program has no command line
    if OS == "esp32" { ref out.push("main"); }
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

// exePath is this program's executable as an absolute path: the file
// /proc/self/exe links to on Linux (inside an AppImage, the file in the
// mounted image; $APPIMAGE names the image itself), _NSGetExecutablePath
// with symbolic links resolved on macOS, GetModuleFileNameW on Windows.
fn exePath() : str ! fs.IoError { sysExePath() }

// currentDir is the working directory, as an absolute path (getcwd,
// GetCurrentDirectoryW).
fn currentDir() : str ! fs.IoError { sysCurrentDir() }

// setCurrentDir changes the working directory, for the whole process
// (every thread and task): relative paths resolve against it from then
// on, and programs started later begin in it (chdir,
// SetCurrentDirectoryW).
fn setCurrentDir(str path) : void ! fs.IoError { sysSetCurrentDir(path) }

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

// SchedStats is what the task scheduler holds at a moment (schedStats):
// counters read with a load each, so the figures need not add up exactly
// while tasks start and finish. All zero before the first spawn or await.
struct SchedStats {
    int workers;              // worker threads running tasks (blocked ones included, retired ones not)
    int fibers;               // fibers made: a task's stack and registers, kept for the next task
    int fibersInUse;          // fibers running or parked tasks (fibers - fibersPooled)
    int fibersPooled;         // fibers waiting for a task
    int stacksWarm;           // fibers whose stack has been started (and not given back whole since)
    int stackBytesReserved;   // address space reserved for stacks (1 MiB a stack)
    int stackBytesCommitted;  // memory stacks hold, as measured when each was last trimmed (16 KiB, 64 KiB on Windows, for one not measured yet)
    int stackBytesTrimmed;    // stack pages given back so far, bytes: from fibers parked or pooled for a while, below where they stopped
    int stackHighest;         // the deepest any stack has been seen to go, bytes
    [7]int stackDepths;       // fibers by the deepest their stack was seen to go: up to 16, 32, 64, 128, 256, 512 KiB and 1 MiB
}

// MemStats is what the process holds in memory at a moment (memStats),
// as the system and the C library count it; -1 where they don't say.
struct MemStats {
    int resident;             // resident memory now: Linux's RSS, macOS's resident size, Windows's working set
    int peakResident;         // the most resident memory so far (getrusage's maxrss; Windows's peak working set)
    int cHeapInUse;           // bytes the C library's heap has handed out and not had back (malloc's; Bismuth's own heap is BismuthAllocator's to count)
    int cHeapMapped;          // memory the C library's heap holds from the system, in use or free
}

// memStats reports the process's resident memory and the C library's heap:
// glibc's mallinfo2 (looked up at run time: glibc 2.33 and later; -1
// before), macOS's default malloc zone, Windows's process heap (UCRT's
// malloc). The C heap's figures walk its arenas or zones, so call it to
// log, and keep it out of hot loops.
fn memStats() : MemStats { sysMemStats() }

// StackDepth is one fiber's deepest stack (deepestStacks).
struct StackDepth {
    int bytes;                // the deepest its stack has been seen to go
    int spawnSite;            // the code address of the spawn that started the task it was running then
    bool inUse;               // it runs (or parks in) a task now
}

// schedStats reports the task scheduler's threads, fibers and their
// stacks, to set beside BismuthAllocator.committedBytes when working out
// what a server's memory is.
fn schedStats() : SchedStats {
    unsafe {
        let fibers = core.rtFibers();
        let pooled = core.rtFibersPooled();
        SchedStats {
            workers: core.rtWorkers(),
            fibers: fibers,
            fibersInUse: max(fibers - pooled, 0),
            fibersPooled: pooled,
            stacksWarm: core.rtStacksWarm(),
            stackBytesReserved: core.rtStackBytesReserved(),
            stackBytesCommitted: core.rtStackBytesCommitted(),
            stackBytesTrimmed: core.rtStackBytesTrimmed(),
            stackHighest: core.rtStackHighest(),
            stackDepths: [core.rtStackDepths(0), core.rtStackDepths(1), core.rtStackDepths(2), core.rtStackDepths(3), core.rtStackDepths(4), core.rtStackDepths(5), core.rtStackDepths(6)],
        }
    }
}

// deepestStacks lists the n fibers whose stacks have been seen to go
// deepest, deepest first, to find which tasks need deep stacks: each
// spawnSite is the code address of the spawn that started the task
// (its thunk, named after the spawned function in the executable's
// symbols; on a position-independent executable, less the load address
// /proc/self/maps shows). A stack is measured when the scheduler trims it
// (parked or pooled for about a second), so tasks that never wait long
// are not listed. It walks every fiber, so keep it to diagnostics.
fn deepestStacks(int n) : List<StackDepth> {
    var List<StackDepth> out = List<StackDepth>();
    unsafe {
        for d in core.rtStackDeepest(n) { ref out.push(StackDepth { bytes: d.0, spawnSite: d.1, inUse: d.2 }); }
    }
    out
}
