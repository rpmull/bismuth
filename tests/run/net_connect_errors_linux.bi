// tcpConnect reports why a connect failed from the system's error number:
// a closed port is Refused, a route the system has not (a broadcast
// address, which TCP cannot connect to) is Io naming it, not Refused.

import std.net;

async fn attempt(str addr) : str {
    match await net.tcpConnect(addr, 2.s) {
        Ok(s) => "connected",
        Err(e) => match e {
            Refused(a) => "refused {a == addr}",
            Timeout => "timeout",
            Io(m) => "io {m.contains("network unreachable")} {m.contains("(error ")} {m.startsWith("connect to {addr}: ")}",
            _ => "other {e}",
        },
    }
}

fn main() : void ! net.NetError {
    // a port that was just free
    let l = net.tcpListen("127.0.0.1:0")?;
    let port = l.port();
    l.close();
    print("closed port: {await attempt("127.0.0.1:{port}")}");
    print("broadcast: {await attempt("255.255.255.255:80")}");
}
