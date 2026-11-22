// Socket options Windows does not have, over loopback: SO_REUSEPORT (two
// listeners share a port when both ask for it, and a third without it is
// refused; Windows' SO_REUSEADDR would let it take the port) and binding to
// a device (SO_BINDTODEVICE: an unknown name fails, "lo" works where
// allowed). The rest is net_sockopt.bi.
import std.net;

fn main() : void ! net.NetError {
    let a = net.tcpListen("127.0.0.1:0", 16, { reusePort: true })?;
    let b = net.tcpListen("127.0.0.1:{a.port()}", 16, { reusePort: true })?;
    print("reusePort: both on one port {a.port() == b.port()} flag {b.reusePort()?}");
    print("taken port without it fails: {net.tcpListen("127.0.0.1:{a.port()}").isErr()}");

    print("unknown device fails: {net.udpBind("127.0.0.1:0", { device: "nosuchdev0" }).isErr()}");
    match net.tcpListen("127.0.0.1:0", 16, { device: "lo" }) {
        Ok(x) => print("bound to lo or not permitted: true"),
        Err(e) => print("bound to lo or not permitted: {"{e}".contains("error 1)")}"),
    }
}
