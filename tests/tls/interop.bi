// std.net.tls against OpenSSL: `openssl s_client` talking to this server
// and this client talking to `openssl s_server`, over TLS 1.3 and 1.2,
// with ECDSA, RSA and Ed25519 certificates made by std.crypto.x509 (which
// OpenSSL must accept), a HelloRetryRequest each way, other cipher suites
// and signature schemes, ALPN and client certificates. Prints "skip: no
// openssl command" when there is none, as tests/rt_misc.bi expects.
import std.net;
import std.net.tls;
import std.crypto;
import std.crypto.x509;
import std.io.fs;
import std.os;
import std.os.process;

// The cases that don't test a particular suite pin ChaCha20-Poly1305 on
// the openssl side (-ciphersuites for TLS 1.3, -cipher for 1.2), so they
// check that path whatever order this OpenSSL prefers by default.
const CHACHA13 = "TLS_CHACHA20_POLY1305_SHA256";
const CHACHA12_ECDSA = "ECDHE-ECDSA-CHACHA20-POLY1305";
const CHACHA12_RSA = "ECDHE-RSA-CHACHA20-POLY1305";

const RSA_KEY = "-----BEGIN PRIVATE KEY-----\nMIIEvwIBADANBgkqhkiG9w0BAQEFAASCBKkwggSlAgEAAoIBAQDFLIIy5puw8CFF\n4fT31Jqk+OBYq/Iwz3bG+QMwCLLod9I+fvnszg8aaYhcIH3wVP4CF0+FAcn9xNOu\nYVEg+IdXDxoB3FC/awBje1Km/uqKHpuMNTCO6n93sTZ71d93zivBsxwl4zMASIfd\nqbW+iWuHswkrL/UbxRqhwJR4VoJdtnSLWHVirHSMkpBrf20zjEo/HZuS4BQW7FF6\nNpg7CmjqlbUsIFcIN7EZyKq7qMbK4KtWX1BJzT7dPnc7X1YEnisttK167Q1OU0DH\nztMroJlat6bMq6UgIxbVD0T2d8OZLH9RjDG9hvmZUut8STQkrXyYerRg+lyITSTX\nh2zz0V/jAgMBAAECggEAFaLiMKK0j/BxvkDiyDU4uQSkXaaUn32Mi530lxdFRpQr\nanc1hqI/7waIk49vMmmpK+KR88bz+thX4ClGpUcQVuHN2UlrRO4Bb2kvcyrC4uAj\n8nk9uFkMHr6/+0vHR1bE327/ljq9tHjBC/Zc/qkGty/SwD31eBQjbX97606W5KB4\n7AFe4x6JbKz6cuKhY6HsL86vU7DeOtmQE0xDukyubr3a67EV3fh2TpFTVJ5w0l9K\n1z7jwn0oKSVLvGzBjWvNswQvuigNlLNKQaCv6WGY0+milGadXw92TbNCafGJW9qK\nJsSu8tn98Jvnt6zLbxl40ccICsFLDWXJnZqLQdJS0QKBgQDyN0p7p3fz4pOiUHxO\n2pCIdTbP+m0E50lp+t9MIUaDiOiJbAMPqedP5HD97Wndnn7Id8YVJVd/ODXcMK7E\nvQKfo85g7zpHkgyR+r7Sbeq+tkq3uuOAXiVlKm401txw9etEH53f/Y9ZEcwEZXYw\n5Q7EO4V68Hr0hc7P6DLH0yS00wKBgQDQZQYzhjiGCB6JTEtRhw2rQ9h69B/DiJEE\n5+6xX5xkagyn14mQhPqiEOvjoL4MuWXrQFvuim6kPdZ4fIfzk30tEbDOErXBECqZ\nDcfqmNAryWCL0nbvkZodV+p6mz0oDJLo4enYGAmutiE04oNghJf6MSSBH24YTMqU\n0ZC9G33+sQKBgQDUHtvZ4tXH/htwwK+8luiQuKYiCZxD+RFwAMZhc5q/Qrzy7GbZ\n5t+uNc9Gcg6OiWlawpn0ltlDjsSMaw4DOcv8ZoYsmhUd7KeZiFBpFN3J2vcgZEks\neEajjD8rgydWveclp9KpAPPy+wUCrKCPPWprK/0/py7myfBOX3lpSl4RBQKBgQDK\noGAeOzS8hiqC328gr4uH6mkUbEhyTFiNh6KcTtX3APKbRETbA6HbcU6bvxDruF00\nGBkLYQjho8rkzlk2akM9TkU2qhSVy01QEok/PySyXpUEfzjsCgvq2jAA1O7rAQbb\nb8Z7Oiw395lkHZcWgvZu69eNwWzALfKQLxBn/9JLkQKBgQC79ZytwPnwZePqHLd4\nR4rbGlJFAzWFKZCo2KCp0HQenavrtWqDvzU0kL3xV0pUmiD1dhZLAxdEUmDQYVlB\nvt/XTNOWQfycOaGcmdFiTxa/1f9GyhfX4kV0bBlRMcUei/W6iAJmLW1anK/fjQgz\nGUsYf1Y5vG509Tlb6OsxkEq06Q==\n-----END PRIVATE KEY-----\n";

fn p256(str seed) : crypto.PrivateKey { crypto.PrivateKey.P256(crypto.P256Key.fromBytes(crypto.sha256(seed.bytes())).expect("p256")) }
fn ed(str seed) : crypto.PrivateKey { crypto.PrivateKey.Ed25519(crypto.Ed25519Key.fromSeed(crypto.sha256(seed.bytes())).expect("ed25519")) }

struct Files {
    str dir;
    str ca;
    str clientCa;
}

fn writeKey(str dir, str name, view x509.Certificate ca, view crypto.PrivateKey caKey, view crypto.PrivateKey key, List<str> eku) : tls.CertifiedKey {
    let cert = x509.issue({ subject: x509.Name.cn(name), dnsNames: ["localhost"], ipAddresses: ["127.0.0.1"], extKeyUsage: eku }, key.publicKey(), ca, caKey).expect("issue");
    fs.write("{dir}/{name}.pem", cert.encodePem()).expect("write");
    fs.write("{dir}/{name}.key", key.encodePem()).expect("write");
    tls.CertifiedKey.new([cert], key).expect("certified key")
}

fn freePort() : int ! net.NetError {
    let l = net.tcpListen("127.0.0.1:0")?;
    let p = l.port();
    l.close();
    p
}

fn brief(view net.NetError e) : str {
    match e {
        Tls(m) => m,
        _ => "{e}",
    }
}

// serveOne answers one line from one connection with what was negotiated.
async fn serveOne(net.Listener l, tls.ServerConfig cfg) : str ! net.NetError {
    let raw = await l.accept(10.s)?;
    let s = match await cfg.accept(raw, 10.s) {
        Ok(x) => x,
        Err(e) => {
            raw.close();
            return "server failed: {brief(e)}";
        },
    };
    let i = tls.info(s);
    let line = await s.readLine()?;
    await s.writeText("{line} over {i.version} {i.cipherSuite} alpn [{i.alpn}] client [{i.peerCertificates.len() > 0 ? i.peerCertificates[0].subject.commonName() : "-"}]\n")?;
    s.close();
    "ok"
}

// sClient runs openssl s_client against this server.
fn sClient(str label, view Files f, view tls.ServerConfig cfg, List<str> args) : void ! net.NetError {
    let l = net.tcpListen("127.0.0.1:0")?;
    let t = spawn serveOne(l, cfg);
    var List<str> argv = ["openssl", "s_client", "-connect", "127.0.0.1:{l.port()}", "-CAfile", f.ca, "-verify_return_error", "-quiet"];
    ref argv.append(args);
    let out = match process.start(argv, { stdin: .pipe, stdout: .pipe, stderr: .pipe }) {
        Ok(c) => match c.output("hello\n") {
            Ok(o) => o.stdout.trim(),
            Err(e) => "{e}",
        },
        Err(e) => "{e}",
    };
    let server = match await t {
        Ok(x) => x,
        Err(e) => "server: {e}",
    };
    print("s_client {label}: {out == "" ? "(nothing)" : out} [{server}]");
}

// sServer starts openssl s_server and connects this client to it.
fn sServer(str label, view Files f, str name, List<str> args, view tls.Options opts) : void ! net.NetError {
    let port = freePort()?;
    var List<str> argv = ["openssl", "s_server", "-accept", "127.0.0.1:{port}", "-cert", "{f.dir}/{name}.pem", "-key", "{f.dir}/{name}.key", "-www", "-quiet"];
    ref argv.append(args);
    let child = match process.start(argv, { stdin: .pipe, stdout: .discard, stderr: .discard }) {
        Ok(c) => c,
        Err(e) => {
            print("s_server {label}: cannot start: {e}");
            return;
        },
    };
    // wait for it to listen
    for i in 0..100 {
        match await net.tcpConnect("127.0.0.1:{port}", 1.s) {
            Ok(s) => {
                s.close();
                break;
            },
            Err(e) => { sleep(50.ms); },
        }
    }
    var o = opts;
    var roots = x509.Roots.new();
    (ref roots.addPem(fs.readText(f.ca).expect("ca"))).expect("ca");
    o.roots = roots;
    if o.serverName == "" { o.serverName = "localhost"; }
    match await tls.connect("127.0.0.1:{port}", o) {
        Ok(s) => {
            let i = tls.info(s);
            await s.writeText("GET / HTTP/1.0\r\n\r\n")?;
            let first = await s.readLine()?;
            let rest = await s.readAll()?;
            print("s_server {label}: {first} over {i.version} {i.cipherSuite} alpn [{i.alpn}] server [{i.peerCertificates[0].subject.commonName()}]");
        },
        Err(e) => print("s_server {label}: failed: {brief(e)}"),
    }
    let k = child.kill();
    let w = child.wait();
}

fn main() : void ! net.NetError {
    match process.run(["openssl", "version"]) {
        Ok(r) => {
            if !r.status.success() {
                print("skip: no openssl command");
                return;
            }
        },
        Err(e) => {
            print("skip: no openssl command");
            return;
        },
    }
    let dir = "{os.env("TMPDIR") ?? "/tmp"}/bismuth-tls-interop-{os.pid()}";
    let made = fs.makeDir(dir);
    let caKey = p256("interop ca");
    let ca = x509.selfSigned({ subject: x509.Name.cn("Interop CA"), isCa: true }, caKey).expect("ca");
    let clientCaKey = ed("interop client ca");
    let clientCa = x509.selfSigned({ subject: x509.Name.cn("Interop Client CA"), isCa: true }, clientCaKey).expect("client ca");
    let f = Files { dir: dir, ca: "{dir}/ca.pem", clientCa: "{dir}/clientca.pem" };
    fs.write(f.ca, ca.encodePem()).expect("write");
    fs.write(f.clientCa, clientCa.encodePem()).expect("write");
    let List<str> server = [x509.EKU_SERVER_AUTH];
    let ecdsa = writeKey(dir, "ecdsa", ca, caKey, p256("interop ecdsa"), server);
    let rsa = writeKey(dir, "rsa", ca, caKey, crypto.PrivateKey.parsePem(RSA_KEY).expect("rsa"), server);
    let edk = writeKey(dir, "ed25519", ca, caKey, ed("interop ed25519"), server);
    let client = writeKey(dir, "client", clientCa, clientCaKey, p256("interop client"), [x509.EKU_CLIENT_AUTH]);

    print("== openssl s_client, this server");
    let ecCfg = tls.ServerConfig.new({ certs: [ecdsa], alpn: ["h2", "http/1.1"] })?;
    let rsaCfg = tls.ServerConfig.new({ certs: [rsa] })?;
    let edCfg = tls.ServerConfig.new({ certs: [edk] })?;
    sClient("TLS 1.3", f, ecCfg, ["-tls1_3", "-ciphersuites", CHACHA13])?;
    sClient("TLS 1.2", f, ecCfg, ["-tls1_2", "-cipher", CHACHA12_ECDSA])?;
    sClient("TLS 1.3 AES-256-GCM", f, ecCfg, ["-tls1_3", "-ciphersuites", "TLS_AES_256_GCM_SHA384"])?;
    sClient("TLS 1.3 AES-128-GCM", f, ecCfg, ["-tls1_3", "-ciphersuites", "TLS_AES_128_GCM_SHA256"])?;
    sClient("TLS 1.2 ECDHE-ECDSA-AES128-GCM-SHA256", f, ecCfg, ["-tls1_2", "-cipher", "ECDHE-ECDSA-AES128-GCM-SHA256"])?;
    sClient("TLS 1.2 ECDHE-ECDSA-AES256-GCM-SHA384", f, ecCfg, ["-tls1_2", "-cipher", "ECDHE-ECDSA-AES256-GCM-SHA384"])?;
    sClient("HelloRetryRequest (X448 share, P-256 listed)", f, ecCfg, ["-tls1_3", "-groups", "X448:P-256", "-ciphersuites", CHACHA13])?;
    sClient("TLS 1.2 P-256", f, ecCfg, ["-tls1_2", "-groups", "P-256", "-cipher", CHACHA12_ECDSA])?;
    sClient("ALPN", f, ecCfg, ["-alpn", "http/1.1", "-ciphersuites", CHACHA13])?;
    sClient("RSA TLS 1.3 rsa_pss_rsae_sha384", f, rsaCfg, ["-tls1_3", "-sigalgs", "rsa_pss_rsae_sha384", "-ciphersuites", CHACHA13])?;
    sClient("RSA TLS 1.2 rsa_pkcs1_sha256", f, rsaCfg, ["-tls1_2", "-sigalgs", "RSA+SHA256", "-cipher", CHACHA12_RSA])?;
    sClient("RSA TLS 1.2 ECDHE-RSA-AES256-GCM-SHA384", f, rsaCfg, ["-tls1_2", "-cipher", "ECDHE-RSA-AES256-GCM-SHA384"])?;
    sClient("Ed25519 TLS 1.3", f, edCfg, ["-tls1_3", "-ciphersuites", CHACHA13])?;
    sClient("Ed25519 TLS 1.2", f, edCfg, ["-tls1_2", "-cipher", CHACHA12_ECDSA])?;
    var auth = x509.Roots.new();
    ref auth.add(clientCa);
    let authCfg = tls.ServerConfig.new({ certs: [ecdsa], clientAuth: .Required, clientRoots: auth })?;
    sClient("client certificate TLS 1.3", f, authCfg, ["-tls1_3", "-cert", "{dir}/client.pem", "-key", "{dir}/client.key", "-ciphersuites", CHACHA13])?;
    sClient("client certificate TLS 1.2", f, authCfg, ["-tls1_2", "-cert", "{dir}/client.pem", "-key", "{dir}/client.key", "-cipher", CHACHA12_ECDSA])?;

    print("== this client, openssl s_server");
    sServer("ECDSA", f, "ecdsa", ["-ciphersuites", CHACHA13], {})?;
    sServer("ECDSA TLS 1.2", f, "ecdsa", ["-tls1_2", "-cipher", CHACHA12_ECDSA], {})?;
    sServer("HelloRetryRequest (P-256 only)", f, "ecdsa", ["-groups", "P-256", "-ciphersuites", CHACHA13], {})?;
    sServer("AES-256-GCM", f, "ecdsa", ["-ciphersuites", "TLS_AES_256_GCM_SHA384"], {})?;
    sServer("TLS 1.2 AES-128-GCM", f, "ecdsa", ["-tls1_2", "-cipher", "ECDHE-ECDSA-AES128-GCM-SHA256"], {})?;
    sServer("RSA", f, "rsa", ["-ciphersuites", CHACHA13], {})?;
    sServer("RSA TLS 1.2", f, "rsa", ["-tls1_2", "-cipher", CHACHA12_RSA], {})?;
    sServer("Ed25519", f, "ed25519", ["-ciphersuites", CHACHA13], {})?;
    sServer("ALPN", f, "ecdsa", ["-alpn", "h2,http/1.1", "-ciphersuites", CHACHA13], { alpn: ["http/1.1"] })?;
    sServer("client certificate", f, "ecdsa", ["-Verify", "1", "-CAfile", f.clientCa, "-ciphersuites", CHACHA13], { clientCert: client })?;
    sServer("client certificate TLS 1.2", f, "ecdsa", ["-tls1_2", "-Verify", "1", "-CAfile", f.clientCa, "-cipher", CHACHA12_ECDSA], { clientCert: client })?;
    sServer("wrong name", f, "ecdsa", List<str>(), { serverName: "other.test" })?;

    for n in ["ca.pem", "clientca.pem", "ecdsa.pem", "ecdsa.key", "rsa.pem", "rsa.key", "ed25519.pem", "ed25519.key", "client.pem", "client.key"] {
        let r = fs.remove("{dir}/{n}");
    }
    let r = fs.remove(dir);
}
