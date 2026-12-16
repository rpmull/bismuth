// process numbers for Linux (glibc). glibc's posix_spawn starts the child
// with clone(CLONE_VM | CLONE_VFORK) and execve: no copy of this process's
// memory, and exec errors come back as its result.

@cname("pipe2") extern c fn c_pipe2(*i32 fds, i32 flags) : i32;
@cname("dlsym") extern c fn c_dlsym(*u8 handle, *u8 name) : *u8;

const O_CLOEXEC = 524288;
const O_NONBLOCK = 2048;
const EAGAIN = 11;
const SPAWN_FLAGS = 0;
const POSIX_SPAWN_SETSID = 128;     // glibc 2.26 and later

// The pipe's ends close on exec, so other children never inherit them;
// the child's own end becomes its fd 0, 1 or 2 through dup2.
fn makePipe(*i32 fds) : i32 unsafe { c_pipe2(fds, O_CLOEXEC) }

fn inheritFd(*u8 fa, i32 fd) {}

// Functions newer than the glibc a program may meet are looked up at run
// time: posix_spawn_file_actions_addchdir_np (2.29) and
// posix_spawn_file_actions_addclosefrom_np (2.34). Cached in [0] and [1],
// [2] set once looked up.
fn spawnFns() : *int unsafe {
    let st = mem.cast<int>(core.static<[3]int>("process.fns"));
    if st[2] == 0 {
        st[0] = core.bitcast<int>(c_dlsym(mem.null<u8>(), "posix_spawn_file_actions_addchdir_np".cstr()));
        st[1] = core.bitcast<int>(c_dlsym(mem.null<u8>(), "posix_spawn_file_actions_addclosefrom_np".cstr()));
        st[2] = 1;
    }
    st
}

type AddChdir = extern c fn(*u8, *u8) : i32;
type AddClosefrom = extern c fn(*u8, i32) : i32;

fn addChdir(*u8 fa, str dir) : bool unsafe {
    let f = spawnFns()[0];
    if f == 0 { return false; }
    core.bitcast<AddChdir>(f)(fa, dir.cstr());
    true
}

// closeOthers closes every fd above 2 in the child but those in keep:
// std's files and sockets are not opened close-on-exec, and must not leak
// into it. Below the highest kept one each other number is closed on its
// own (a number not open is passed over), past it closefrom; a kept one is
// dup2'd onto itself, which clears its close-on-exec.
fn closeOthers(*u8 fa, view List<int> keep) unsafe {
    var top = 2;
    for fd in keep {
        if fd > top { top = fd; }
    }
    for fd in 3..top + 1 {
        if keep.contains(fd) {
            c_actionsDup2(fa, i32.wrap(fd), i32.wrap(fd));
        } else {
            c_actionsClose(fa, i32.wrap(fd));
        }
    }
    let f = spawnFns()[1];
    if f != 0 { core.bitcast<AddClosefrom>(f)(fa, i32.wrap(top + 1)); }
}

// environ is this process's environment. A data symbol: dlsym finds it
// where an extern declaration cannot (bic has no extern variables yet).
fn environ() : **u8 unsafe {
    let p = c_dlsym(mem.null<u8>(), "environ".cstr());
    if mem.isNull(p) { return mem.null<*u8>(); }
    mem.cast<**u8>(p)[0]
}
