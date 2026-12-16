// process numbers for macOS. libSystem's posix_spawn is a system call.

@cname("pipe") extern c fn c_pipe(*i32 fds) : i32;
@cname("_NSGetEnviron") extern c fn c_nsGetEnviron() : ***u8;
@cname("posix_spawn_file_actions_addchdir_np") extern c fn c_actionsChdir(*u8 fa, *u8 path) : i32;
@cname("posix_spawn_file_actions_addinherit_np") extern c fn c_actionsInherit(*u8 fa, i32 fd) : i32;

const O_NONBLOCK = 4;
const EAGAIN = 35;
// POSIX_SPAWN_CLOEXEC_DEFAULT: the child gets only the fds the file
// actions name, so std's files and sockets never leak into it
const SPAWN_FLAGS = 16384;
const POSIX_SPAWN_SETSID = 1024;    // macOS 10.15 and later

// No pipe2 on macOS. CLOEXEC_DEFAULT keeps other children from inheriting
// these ends; close-on-exec covers plain exec too.
fn makePipe(*i32 fds) : i32 unsafe {
    if c_pipe(fds) != 0 { return -1; }
    c_fcntl(fds[0], 2, 1);  // F_SETFD FD_CLOEXEC
    c_fcntl(fds[1], 2, 1);
    0
}

fn inheritFd(*u8 fa, i32 fd) unsafe { c_actionsInherit(fa, fd); }

fn addChdir(*u8 fa, str dir) : bool unsafe {
    c_actionsChdir(fa, dir.cstr());
    true
}

// closeOthers: CLOEXEC_DEFAULT closes every fd the actions don't name, so
// the kept ones are named
fn closeOthers(*u8 fa, view List<int> keep) unsafe {
    for fd in keep {
        if fd > 2 { c_actionsInherit(fa, i32.wrap(fd)); }
    }
}

fn environ() : **u8 unsafe { c_nsGetEnviron()[0] }
