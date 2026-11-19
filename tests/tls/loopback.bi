// TLS over loopback, with the certificates tests/tls_test.go makes in
// $BI_TLS_DIR: a CA (ca.pem) and a server certificate for localhost and
// 127.0.0.1 (cert.pem, key.pem). Prints "skip: no OpenSSL" without one.
import std.net;
import std.net.tls;
import std.net.http;
import std.net.ws;
import std.os;

async fn echoOnce(net.Listener l, tls.ServerConfig cfg) : str ! net.NetError {
    let raw = await l.accept(5.s)?;
    let s = await cfg.accept(raw)?;
    let line = await s.readLine()?;
    await s.writeText("secure {line}\n")?;
    s.shutdown()?;
    "served over TLS {s.isTls()}"
}

// failOnce accepts one connection whose handshake the client abandons.
async fn failOnce(net.Listener l, tls.ServerConfig cfg) : bool ! net.NetError {
    let raw = await l.accept(5.s)?;
    let r = await cfg.accept(raw);
    r.isErr()
}

fn verifyFailed(view net.NetError e) : bool {
    match e {
        Tls(m) => m.contains("verify failed"),
        _ => false,
    }
}

fn main() : void ! net.NetError {
    if !tls.available() {
        print("skip: no OpenSSL");
        return;
    }
    print("OpenSSL loaded: {tls.version().startsWith("OpenSSL")}");
    let dir = os.env("BI_TLS_DIR") ?? ".";
    let ca = "{dir}/ca.pem";
    let cfg = tls.serverConfig("{dir}/cert.pem", "{dir}/key.pem")?;
    let l = net.tcpListen("127.0.0.1:0")?;
    let port = l.port();

    let t1 = spawn echoOnce(l, cfg);
    let s = await net.tls.connect("localhost:{port}", { caFile: ca })?;
    print("version {s.tlsVersion() == "TLSv1.3" || s.tlsVersion() == "TLSv1.2"} tls {s.isTls()}");
    await s.writeText("hello\n")?;
    print(await s.readLine()?);
    let rest = await s.readText()?;
    print("end: {rest.len}");
    print("{await t1}");

    let t2 = spawn echoOnce(l, cfg);
    let byIp = await net.tls.connect("127.0.0.1:{port}", { caFile: ca })?;
    await byIp.writeText("by address\n")?;
    print(await byIp.readLine()?);
    print("{await t2}");

    let t3 = spawn failOnce(l, cfg);
    match await net.tls.connect("localhost:{port}") {
        Ok(x) => print("unexpected: the system trusts the test CA"),
        Err(e) => print("system CAs reject it: {verifyFailed(e)}"),
    }
    print("server saw the failure: {await t3}");

    let t4 = spawn failOnce(l, cfg);
    match await net.tls.connect("127.0.0.1:{port}", { caFile: ca, serverName: "example.com" }) {
        Ok(x) => print("unexpected: wrong name accepted"),
        Err(e) => print("wrong name rejected: {verifyFailed(e)}"),
    }
    print("server saw the failure: {await t4}");

    let t5 = spawn echoOnce(l, cfg);
    let insecure = await net.tls.connect("127.0.0.1:{port}", { verify: false })?;
    await insecure.writeText("unverified\n")?;
    print(await insecure.readLine()?);
    print("{await t5}");

    // a plain client cannot talk to the TLS server, nor a TLS client to a plain one
    let plain = net.tcpListen("127.0.0.1:0")?;
    let t6 = spawn plainEcho(plain);
    match await net.tls.connect("127.0.0.1:{plain.port()}", { caFile: ca, timeout: 2.s }) {
        Ok(x) => print("unexpected TLS to a plain server"),
        Err(e) => print("plain server: {isTls(e)}"),
    }
    let ignored = await t6;

    match tls.serverConfig("{dir}/missing.pem", "{dir}/key.pem") {
        Ok(c) => print("unexpected config"),
        Err(e) => print("missing certificate: {isTls(e)}"),
    }

    // https and wss on the same certificate
    var app = http.Server.new();
    ref app.get("/hi", req => http.Response.text(200, "hello over https"));
    ref app.post("/echo", req => http.Response.text(200, req.body));
    ref app.websocket("/ws", (http.Request req, ws.Socket sock) => {
        match await sock.recv() {
            Ok(m) => match m {
                Text(t) => { let ignored = await sock.send("wss {t}"); },
                Binary(b) => {},
            },
            Err(e) => {},
        }
    });
    let hl = net.tcpListen("127.0.0.1:0")?;
    let base = "https://localhost:{hl.port()}";
    let server = spawn app.serveTls(hl, cfg);
    let opts = tls.Options { caFile: ca };
    let r = (await http.send({ url: "{base}/hi", tlsOptions: opts })).expect("https get");
    print("https: {r.status} {r.body}");
    let c = http.Client.new();
    for i in 0..2 {
        let p = (await c.send({ method: "POST", url: "{base}/echo", body: "round {i}", tlsOptions: opts })).expect("https post");
        print("kept-alive https: {p.body}");
    }
    c.close();
    match await http.get("{base}/hi") {
        Ok(x) => print("unexpected: https without the CA"),
        Err(e) => print("https without the CA: {e.isTlsError()}"),
    }
    let w = (await ws.connect("wss://localhost:{hl.port()}/ws", { tlsOptions: opts })).expect("wss");
    (await w.send("message")).expect("send");
    print("{(await w.recv()).expect("recv")}");
    server.cancel();
}

async fn plainEcho(net.Listener l) : void ! net.NetError {
    let c = await l.accept(5.s)?;
    await c.writeText("HTTP/1.1 400 Bad Request\r\n\r\n")?;
    c.close();
}

fn isTls(view net.NetError e) : bool {
    match e {
        Tls(m) => true,
        _ => false,
    }
}

impl http.HttpError {
    fn isTlsError(view self) : bool {
        match self {
            Tls(m) => m.contains("verify failed"),
            _ => false,
        }
    }
}
