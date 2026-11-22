// std.os.process on Linux: newProcessGroup and newSession put the child
// in a process group or session of its own, and terminate sends SIGTERM.

import std.os;
import std.os.process;

@cname("getpid") extern c fn c_getpid() : i32;
@cname("getpgid") extern c fn c_getpgid(i32 pid) : i32;
@cname("getsid") extern c fn c_getsid(i32 pid) : i32;

fn main() : void ! process.ProcessError {
    let a = os.args();
    if a.len > 1 {
        if a[1] == "--ids" {
            unsafe {
                let pid = c_getpid();
                print("own group {c_getpgid(0) == pid}, own session {c_getsid(0) == pid}");
            }
        } else if a[1] == "--sleep" {
            sleep(30.s);
        }
        return;
    }
    let me = a[0];
    let plain = process.run([me, "--ids"])?;
    print("default: {plain.stdout.trimEnd()}");
    let pg = process.run([me, "--ids"], { newProcessGroup: true })?;
    print("newProcessGroup: {pg.stdout.trimEnd()}");
    let ns = process.run([me, "--ids"], { newSession: true })?;
    print("newSession: {ns.stdout.trimEnd()}");
    let both = process.run([me, "--ids"], { newSession: true, newProcessGroup: true })?;
    print("both: {both.stdout.trimEnd()}");

    var s = process.start([me, "--sleep"], { newSession: true })?;
    s.terminate()?;
    print("terminated: {s.wait()?}");
}
