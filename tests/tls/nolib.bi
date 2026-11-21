// TLS needs no OpenSSL (tests/rt_misc.bi runs this with BISMUTH_LIBSSL
// naming a missing library, which std.net.tls no longer reads): errors
// are the network's, and a server configured in memory works.
import std.net;
import std.net.tls;
import std.net.http;
import std.net.ws;
import std.crypto;
import std.crypto.x509;

async fn serveOne(net.Listener l, tls.ServerConfig cfg) : str ! net.NetError {
    let s = await cfg.accept(await l.accept(5.s)?)?;
    await s.writeText("hello\n")?;
    s.tlsVersion()
}

fn main() {
    print("available {tls.available()}");
    print("connect: {await net.tls.connect("127.0.0.1:1")}");
    print("server: {tls.serverConfig("missing-cert.pem", "missing-key.pem")}");
    print("https: {await http.get("https://127.0.0.1:1/")}");
    print("wss: {await ws.connect("wss://127.0.0.1:1/")}");
    let key = crypto.PrivateKey.Ed25519(crypto.Ed25519Key.fromSeed(crypto.sha256("nolib".bytes())).expect("key"));
    let cert = x509.selfSigned({ subject: x509.Name.cn("localhost"), dnsNames: ["localhost"] }, key).expect("cert");
    let cfg = tls.serverConfigPem(cert.encodePem(), key.encodePem()).expect("config");
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let t = spawn serveOne(l, cfg);
    let s = (await net.tls.connect("localhost:{l.port()}", { verifier: tls.Verifier.pinned([cert.spkiSha256()]) })).expect("connect");
    print("pinned self-signed server: {(await s.readLine()).expect("read")} over {s.tlsVersion()}, server {await t}");
}
