// SO_REUSEPORT over loopback: two listeners share a port when both ask
// for it, and a third without it is refused. Windows has no SO_REUSEPORT
// (its SO_REUSEADDR lets a bind take a port in use), so this runs on Linux.
import std.net;

fn main() : void ! net.NetError {
    let a = net.tcpListen("127.0.0.1:0", 16, { reusePort: true })?;
    let b = net.tcpListen("127.0.0.1:{a.port()}", 16, { reusePort: true })?;
    print("reusePort: both on one port {a.port() == b.port()} flag {b.reusePort()?}");
    print("taken port without it fails: {net.tcpListen("127.0.0.1:{a.port()}").isErr()}");
}
