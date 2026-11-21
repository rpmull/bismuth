// std.os.signal: signals arrive as values on channels.
import std.os.signal;

extern c fn kill(i32 pid, i32 sig) : i32;
extern c fn getpid() : i32;

async fn waitTerm() : int { await signal.shutdown() }

fn main() unsafe {
    let c = signal.listen([signal.USR1, signal.HUP]);
    kill(getpid(), i32(signal.USR1));
    kill(getpid(), i32(signal.HUP));
    let a = c.recvTimeout(5.s) ?? -1;
    let b = c.recvTimeout(5.s) ?? -1;
    print("{signal.name(a)} {signal.name(b)}");
    // SIGTERM no longer ends the process while listened for
    let t = spawn waitTerm();
    sleep(20.ms);
    kill(getpid(), i32(signal.TERM));
    print("shutdown on {signal.name(await t)}");
    signal.reset(signal.USR1);
    print("still running");
}
