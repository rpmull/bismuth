// .or's fallback is an argument, evaluated before the call: a block that
// returns there would leave the function every time, with or without an error.
// It used to crash the compiler (panic: index -1 out of range) for a
// value that needs dropping, such as a std net.Listener or a str.
// error: or_block_return.bi:18:45: error: this argument always leaves the function, and arguments are evaluated before the call, so .or would never be reached
// error: or_block_return.bi:20:24: error: this argument always leaves the function
// error: or_block_return.bi:23:25: error: this argument always leaves the function, and arguments are evaluated before the call, so the call would never be made
import std.net;

fn name(int x) : str ! int {
    if x > 0 { return x; }
    "n{x}"
}

fn pick(int a, int b) : int { a + b }

fn main() : void ! str {
    let l = net.tcpListen("127.0.0.1:0").or({ return "listen"; });
    print("{l.localAddr()}");
    let n = name(1).or({ return "name"; });
    print(n);
    for i in 0..3 {
        print("{pick(i, { continue; })}");
    }
}
