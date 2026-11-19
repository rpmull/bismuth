// Without OpenSSL (tests/tls_test.go runs this with BISMUTH_LIBSSL naming
// a missing file), TLS fails cleanly with Unsupported and the rest works.
import net;
import tls;
import http;
import ws;

fn main() {
    print("available {tls.available()} version [{tls.version()}]");
    print("connect: {await net.tls.connect("127.0.0.1:1")}");
    print("server: {tls.serverConfig("cert.pem", "key.pem")}");
    print("https: {await http.get("https://127.0.0.1:1/")}");
    print("wss: {await ws.connect("wss://127.0.0.1:1/")}");
    let l = net.tcpListen("127.0.0.1:0").expect("plain sockets still work");
    print("plain listener {l.port() > 0}");
}
