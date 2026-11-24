// TLS over loopback between this client and this server, with
// certificates made in the test: TLS 1.3 and 1.2 with P-256, Ed25519 and
// RSA keys and every cipher suite, a HelloRetryRequest, ALPN, SNI
// certificate selection and a resolver, rotating a certificate while
// serving, client certificates (required and optional), pinned and
// custom verifiers, verification failures (expired, wrong name, unknown
// CA, bad signature), version mismatches, KeyUpdate and a 2 MB echo. The
// default suites depend on the CPU (AES-128-GCM first where std.crypto
// runs it on AES instructions, else ChaCha20-Poly1305): the test runs
// with them off, so it prints ChaCha20-Poly1305 everywhere, and at the
// end checks the order with them on.
import std.net;
import std.net.tls;
import std.crypto;
import std.crypto.x509;

const RSA_KEY = "-----BEGIN PRIVATE KEY-----\nMIIEvwIBADANBgkqhkiG9w0BAQEFAASCBKkwggSlAgEAAoIBAQDFLIIy5puw8CFF\n4fT31Jqk+OBYq/Iwz3bG+QMwCLLod9I+fvnszg8aaYhcIH3wVP4CF0+FAcn9xNOu\nYVEg+IdXDxoB3FC/awBje1Km/uqKHpuMNTCO6n93sTZ71d93zivBsxwl4zMASIfd\nqbW+iWuHswkrL/UbxRqhwJR4VoJdtnSLWHVirHSMkpBrf20zjEo/HZuS4BQW7FF6\nNpg7CmjqlbUsIFcIN7EZyKq7qMbK4KtWX1BJzT7dPnc7X1YEnisttK167Q1OU0DH\nztMroJlat6bMq6UgIxbVD0T2d8OZLH9RjDG9hvmZUut8STQkrXyYerRg+lyITSTX\nh2zz0V/jAgMBAAECggEAFaLiMKK0j/BxvkDiyDU4uQSkXaaUn32Mi530lxdFRpQr\nanc1hqI/7waIk49vMmmpK+KR88bz+thX4ClGpUcQVuHN2UlrRO4Bb2kvcyrC4uAj\n8nk9uFkMHr6/+0vHR1bE327/ljq9tHjBC/Zc/qkGty/SwD31eBQjbX97606W5KB4\n7AFe4x6JbKz6cuKhY6HsL86vU7DeOtmQE0xDukyubr3a67EV3fh2TpFTVJ5w0l9K\n1z7jwn0oKSVLvGzBjWvNswQvuigNlLNKQaCv6WGY0+milGadXw92TbNCafGJW9qK\nJsSu8tn98Jvnt6zLbxl40ccICsFLDWXJnZqLQdJS0QKBgQDyN0p7p3fz4pOiUHxO\n2pCIdTbP+m0E50lp+t9MIUaDiOiJbAMPqedP5HD97Wndnn7Id8YVJVd/ODXcMK7E\nvQKfo85g7zpHkgyR+r7Sbeq+tkq3uuOAXiVlKm401txw9etEH53f/Y9ZEcwEZXYw\n5Q7EO4V68Hr0hc7P6DLH0yS00wKBgQDQZQYzhjiGCB6JTEtRhw2rQ9h69B/DiJEE\n5+6xX5xkagyn14mQhPqiEOvjoL4MuWXrQFvuim6kPdZ4fIfzk30tEbDOErXBECqZ\nDcfqmNAryWCL0nbvkZodV+p6mz0oDJLo4enYGAmutiE04oNghJf6MSSBH24YTMqU\n0ZC9G33+sQKBgQDUHtvZ4tXH/htwwK+8luiQuKYiCZxD+RFwAMZhc5q/Qrzy7GbZ\n5t+uNc9Gcg6OiWlawpn0ltlDjsSMaw4DOcv8ZoYsmhUd7KeZiFBpFN3J2vcgZEks\neEajjD8rgydWveclp9KpAPPy+wUCrKCPPWprK/0/py7myfBOX3lpSl4RBQKBgQDK\noGAeOzS8hiqC328gr4uH6mkUbEhyTFiNh6KcTtX3APKbRETbA6HbcU6bvxDruF00\nGBkLYQjho8rkzlk2akM9TkU2qhSVy01QEok/PySyXpUEfzjsCgvq2jAA1O7rAQbb\nb8Z7Oiw395lkHZcWgvZu69eNwWzALfKQLxBn/9JLkQKBgQC79ZytwPnwZePqHLd4\nR4rbGlJFAzWFKZCo2KCp0HQenavrtWqDvzU0kL3xV0pUmiD1dhZLAxdEUmDQYVlB\nvt/XTNOWQfycOaGcmdFiTxa/1f9GyhfX4kV0bBlRMcUei/W6iAJmLW1anK/fjQgz\nGUsYf1Y5vG509Tlb6OsxkEq06Q==\n-----END PRIVATE KEY-----\n";

fn p256(str seed) : crypto.PrivateKey { crypto.PrivateKey.P256(crypto.P256Key.fromBytes(crypto.sha256(seed.bytes())).expect("p256")) }
fn ed(str seed) : crypto.PrivateKey { crypto.PrivateKey.Ed25519(crypto.Ed25519Key.fromSeed(crypto.sha256(seed.bytes())).expect("ed25519")) }

struct Ca {
    x509.Certificate cert;
    crypto.PrivateKey key;
    x509.Roots roots;
}

fn makeCa(str name) : Ca {
    let key = p256(name);
    let cert = x509.selfSigned({ subject: x509.Name.cn(name), isCa: true }, key).expect("ca");
    var roots = x509.Roots.new();
    ref roots.add(cert);
    Ca { cert: cert, key: key, roots: roots }
}

fn leaf(view Ca ca, str cn, view crypto.PrivateKey key, List<str> names, int notAfter = 0) : tls.CertifiedKey {
    var t = x509.Template { subject: x509.Name.cn(cn), dnsNames: names, ipAddresses: ["127.0.0.1"], extKeyUsage: [x509.EKU_SERVER_AUTH, x509.EKU_CLIENT_AUTH] };
    if notAfter != 0 {
        t.notBefore = notAfter - 86400;
        t.notAfter = notAfter;
    }
    let cert = x509.issue(t, key.publicKey(), ca.cert, ca.key).expect("leaf");
    tls.CertifiedKey.new([cert, ca.cert], key).expect("certified key")
}

fn cn(view List<x509.Certificate> chain) : str { chain.len() > 0 ? chain[0].subject.commonName() : "-" }

fn brief(view net.NetError e) : str {
    match e {
        Tls(m) => m,
        _ => "{e}",
    }
}

// serveOne accepts one connection, answers one line and describes it.
async fn serveOne(net.Listener l, tls.ServerConfig cfg) : str ! net.NetError {
    let raw = await l.accept(5.s)?;
    let s = match await cfg.accept(raw, 5.s) {
        Ok(x) => x,
        Err(e) => {
            await endGracefully(raw);
            return "server failed: {brief(e)}";
        },
    };
    let i = tls.info(s);
    let line = match await s.readLine() {
        Ok(x) => x,
        Err(e) => { return "server read failed: {brief(e)}"; },
    };
    await s.writeText("{line} back\n")?;
    // the client may already have closed the connection
    let ignored = s.shutdown();
    "server {i.version} {i.cipherSuite} alpn [{i.alpn}] sni [{i.serverName}] client [{cn(i.peerCertificates)}]"
}

async fn trial(str label, view tls.ServerConfig cfg, view tls.Options opts, str host = "localhost") : void ! net.NetError {
    let l = net.tcpListen("127.0.0.1:0")?;
    let t = spawn serveOne(l, cfg);
    var client = "";
    match await tls.connect("{host}:{l.port()}", opts) {
        Ok(s) => {
            let i = tls.info(s);
            // a server that refuses the client's certificate says so
            // after the client's handshake is done: the read reports it
            let w = await s.writeText("ping\n");
            client = match await s.readLine() {
                Ok(line) => "client {i.version} {i.cipherSuite} alpn [{i.alpn}] server [{cn(i.peerCertificates)}]: {line}",
                Err(e) => "client read failed: {brief(e)}",
            };
            s.close();
        },
        Err(e) => { client = "client failed: {brief(e)}"; },
    }
    let server = match await t {
        Ok(x) => x,
        Err(e) => "server: {e}",
    };
    print("{label}\n  {client}\n  {server}");
}

async fn bulk(net.Listener l, tls.ServerConfig cfg) : void ! net.NetError {
    let raw = await l.accept(5.s)?;
    let s = await cfg.accept(raw)?;
    var buf = List<u8>();
    var total = 0;
    var h = crypto.Hasher.new(crypto.Hash.Sha256);
    while total < 2097152 {
        ref buf.clear();
        let n = await s.read(ref buf, 65536)?;
        if n == 0 { break; }
        ref h.update(buf);
        await s.writeAll(buf)?;
        total += n;
    }
    s.shutdown()?;
}

fn main() : void ! net.NetError {
    let ca = makeCa("Loopback CA");
    let rsaKey = crypto.PrivateKey.parsePem(RSA_KEY).expect("rsa key");
    let p256Leaf = leaf(ca, "p256.test", p256("p256 leaf"), ["localhost", "p256.test"]);
    let edLeaf = leaf(ca, "ed25519.test", ed("ed leaf"), ["localhost"]);
    let rsaLeaf = leaf(ca, "rsa.test", rsaKey, ["localhost"]);
    let trust = tls.Options { roots: ca.roots };
    crypto.useAesInstructions(false);

    print("== versions, keys and suites");
    for ck in [p256Leaf, edLeaf, rsaLeaf] {
        let cfg = tls.ServerConfig.new({ certs: [ck] })?;
        for v in [tls.Version.Tls13, tls.Version.Tls12] {
            var o = trust;
            o.maxVersion = v;
            await trial("{ck.chain[0].subject.commonName()} {v}", cfg, o)?;
        }
    }
    let ecCfg = tls.ServerConfig.new({ certs: [p256Leaf] })?;
    let rsaCfg = tls.ServerConfig.new({ certs: [rsaLeaf] })?;
    for id in [tls.TLS_AES_128_GCM_SHA256, tls.TLS_AES_256_GCM_SHA384, tls.TLS_CHACHA20_POLY1305_SHA256,
               tls.TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, tls.TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384, tls.TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256] {
        var o = trust;
        o.cipherSuites = [id];
        await trial("suite {tls.suiteName(id)}", ecCfg, o)?;
    }
    for id in [tls.TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256, tls.TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384, tls.TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256] {
        var o = trust;
        o.cipherSuites = [id];
        await trial("suite {tls.suiteName(id)}", rsaCfg, o)?;
    }
    var noRsa12 = trust;
    noRsa12.cipherSuites = [tls.TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256];
    await trial("an RSA suite for an ECDSA certificate", ecCfg, noRsa12)?;

    print("== groups");
    let p256Only = tls.ServerConfig.new({ certs: [p256Leaf], groups: [tls.GROUP_SECP256R1] })?;
    await trial("server wants P-256: HelloRetryRequest", p256Only, trust)?;
    var p256Client = trust;
    p256Client.groups = [tls.GROUP_SECP256R1, tls.GROUP_X25519];
    await trial("client leads with P-256", ecCfg, p256Client)?;
    var tls12p256 = trust;
    tls12p256.maxVersion = .Tls12;
    await trial("TLS 1.2, server wants P-256", p256Only, tls12p256)?;
    var x25519Only = trust;
    x25519Only.groups = [tls.GROUP_X25519];
    await trial("no group in common", p256Only, x25519Only)?;

    print("== ALPN");
    let alpnCfg = tls.ServerConfig.new({ certs: [p256Leaf], alpn: ["h2", "http/1.1"] })?;
    var a1 = trust;
    a1.alpn = ["http/1.1", "h2"];
    await trial("both offered: the server's preference", alpnCfg, a1)?;
    a1.alpn = ["http/1.1"];
    await trial("http/1.1", alpnCfg, a1)?;
    a1.maxVersion = .Tls12;
    await trial("http/1.1 over TLS 1.2", alpnCfg, a1)?;
    var a2 = trust;
    a2.alpn = ["spdy/3"];
    await trial("nothing in common", alpnCfg, a2)?;
    await trial("client offers none", alpnCfg, trust)?;

    print("== SNI, resolver and rotation");
    let aLeaf = leaf(ca, "a.test", p256("a"), ["a.test"]);
    let bLeaf = leaf(ca, "b.test", p256("b"), ["b.test", "*.b.test"]);
    let cLeaf = leaf(ca, "c.test", p256("c"), ["c.test"]);
    let resolved = cLeaf;
    let sniCfg = tls.ServerConfig.new({
        certs: [aLeaf, bLeaf],
        resolve: (view tls.Hello h) => h.serverName == "c.test" ? resolved : null,
    })?;
    for name in ["a.test", "b.test", "www.b.test", "c.test", "d.test"] {
        var o = trust;
        o.serverName = name;
        await trial("SNI {name}", sniCfg, o, "127.0.0.1")?;
    }
    let dual = tls.ServerConfig.new({ certs: [p256Leaf, rsaLeaf] })?;
    var rsaOnly12 = trust;
    rsaOnly12.cipherSuites = [tls.TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256];
    await trial("ECDSA and RSA certificates, a client of RSA suites", dual, rsaOnly12)?;
    var ecOnly12 = trust;
    ecOnly12.cipherSuites = [tls.TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256];
    await trial("ECDSA and RSA certificates, a client of ECDSA suites", dual, ecOnly12)?;
    let rotating = tls.ServerConfig.new({ certs: [p256Leaf] })?;
    await trial("before rotation", rotating, trust)?;
    rotating.setCertificate(leaf(ca, "rotated.test", p256("rotated"), ["localhost"]));
    await trial("after rotation", rotating, trust)?;

    print("== client certificates");
    let clientCa = makeCa("Client CA");
    let alice = leaf(clientCa, "alice", ed("alice"), List<str>());
    let required = tls.ServerConfig.new({ certs: [p256Leaf], clientAuth: .Required, clientRoots: clientCa.roots })?;
    let optional = tls.ServerConfig.new({ certs: [p256Leaf], clientAuth: .Optional, clientRoots: clientCa.roots })?;
    var withCert = trust;
    withCert.clientCert = alice;
    await trial("required, sent", required, withCert)?;
    await trial("required, none", required, trust)?;
    await trial("optional, none", optional, trust)?;
    withCert.maxVersion = .Tls12;
    await trial("required, sent, TLS 1.2", required, withCert)?;
    var tls12 = trust;
    tls12.maxVersion = .Tls12;
    await trial("required, none, TLS 1.2", required, tls12)?;
    var wrongCa = trust;
    wrongCa.clientCert = leaf(ca, "mallory", ed("mallory"), List<str>());
    await trial("required, from another CA", required, wrongCa)?;

    print("== verification");
    let pin = p256Leaf.chain[0].spkiSha256();
    await trial("pinned key", ecCfg, { verifier: tls.Verifier.pinned([pin]) })?;
    await trial("pinned, another key", ecCfg, { verifier: tls.Verifier.pinned([rsaLeaf.chain[0].spkiSha256()]) })?;
    await trial("custom verifier", ecCfg, {
        verifier: tls.Verifier.custom((view tls.PeerInfo p) => {
            if p.chain[0].subject.commonName() != "p256.test" { return "unexpected {p.chain[0].subject}"; }
            if p.serverName != "localhost" { return "unexpected name {p.serverName}"; }
        }),
    })?;
    await trial("custom verifier says no", ecCfg, { verifier: tls.Verifier.custom((view tls.PeerInfo p) => { return "not today"; }) })?;
    await trial("unknown CA", ecCfg, { roots: makeCa("Other CA").roots })?;
    await trial("unknown CA, verify false", ecCfg, { roots: makeCa("Other CA").roots, verify: false })?;
    var wrongName = trust;
    wrongName.serverName = "other.test";
    await trial("wrong name", ecCfg, wrongName, "127.0.0.1")?;
    await trial("by IP address", ecCfg, trust, "127.0.0.1")?;
    let expired = leaf(ca, "expired.test", p256("expired"), ["localhost"], x509.now() - 86400);
    await trial("expired", tls.ServerConfig.new({ certs: [expired] })?, trust)?;
    var forged = p256Leaf;
    forged.chain[0].raw[forged.chain[0].raw.len() - 5] = forged.chain[0].raw[forged.chain[0].raw.len() - 5] ^ 1;
    await trial("bad signature", tls.ServerConfig.new({ certs: [forged] })?, trust)?;

    print("== versions");
    let only13 = tls.ServerConfig.new({ certs: [p256Leaf], minVersion: .Tls13 })?;
    await trial("client TLS 1.2 only, server TLS 1.3 only", only13, tls12)?;
    var only13c = trust;
    only13c.minVersion = .Tls13;
    let only12 = tls.ServerConfig.new({ certs: [p256Leaf], maxVersion: .Tls12 })?;
    await trial("client TLS 1.3 only, server TLS 1.2 only", only12, only13c)?;
    await trial("TLS 1.2 server, default client", only12, trust)?;

    print("== KeyUpdate and 2 MB");
    let l = net.tcpListen("127.0.0.1:0")?;
    let t = spawn bulk(l, ecCfg);
    let s = await tls.connect("localhost:{l.port()}", trust)?;
    var chunk = List<u8>();
    for i in 0..65536 { ref chunk.push(u8.wrap(i * 7)); }
    var sent = crypto.Hasher.new(crypto.Hash.Sha256);
    var back = crypto.Hasher.new(crypto.Hash.Sha256);
    var got = 0;
    var buf = List<u8>();
    for i in 0..32 {
        if i == 16 { tls.keyUpdate(s, true)?; }
        await s.writeAll(chunk)?;
        ref sent.update(chunk);
        while got < (i + 1) * 65536 {
            ref buf.clear();
            let n = await s.read(ref buf, 65536)?;
            if n == 0 { break; }
            ref back.update(buf);
            got += n;
        }
    }
    let rest = await s.readAll()?;
    await t?;
    print("echoed {got} bytes, same {crypto.constantTimeEqual(sent.finish(), back.finish())}, then the end of the stream ({rest.len()} more)");

    print("== not TLS");
    let plain = net.tcpListen("127.0.0.1:0")?;
    let pt = spawn plainEcho(plain);
    match await tls.connect("127.0.0.1:{plain.port()}", trust) {
        Ok(x) => print("unexpected: TLS to a plain server"),
        Err(e) => print("TLS client, plain server: {brief(e)}"),
    }
    await pt?;
    let tl = net.tcpListen("127.0.0.1:0")?;
    let st = spawn serveOne(tl, ecCfg);
    let raw = await net.tcpConnect("127.0.0.1:{tl.port()}")?;
    await raw.writeText("GET / HTTP/1.1\r\n\r\n")?;
    print("plain client, TLS server: {await st}");
    raw.close();

    print("== suite order with AES instructions");
    let aes = crypto.useAesInstructions(true);
    for v in [tls.Version.Tls13, tls.Version.Tls12] {
        var o = trust;
        o.maxVersion = v;
        let got = await defaultSuite(ecCfg, o)?;
        let want = if aes { "AES_128_GCM" } else { "CHACHA20_POLY1305" };
        print("{v}: {if got.contains(want) { "the preferred suite" } else { got }}");
    }
}

// defaultSuite is the suite a handshake with cfg and opts agrees on.
async fn defaultSuite(view tls.ServerConfig cfg, view tls.Options opts) : str ! net.NetError {
    let l = net.tcpListen("127.0.0.1:0")?;
    let t = spawn serveOne(l, cfg);
    let s = await tls.connect("localhost:{l.port()}", opts)?;
    let suite = tls.info(s).cipherSuite;
    let w = await s.writeText("ping\n");
    let back = await s.readLine();
    s.close();
    let server = await t;
    suite
}

async fn plainEcho(net.Listener l) : void ! net.NetError {
    let c = await l.accept(5.s)?;
    // the client's hello first, so the close below has nothing unread
    var hello = List<u8>();
    c.setReadTimeout(5.s);
    let n = await c.read(ref hello)?;
    await c.writeText("HTTP/1.1 400 Bad Request\r\n\r\n")?;
    await endGracefully(c);
}

// endGracefully ends a connection whose peer may still be sending: a
// close with unread data resets it, and on Windows the reset discards what
// was sent before (the alert, the answer) before the peer reads it. So:
// half-close, read until the peer closes (or a second passes), close.
async fn endGracefully(net.Stream c) {
    let ignored = c.shutdown();
    c.setReadTimeout(1.s);
    let rest = await c.readAll();
    c.close();
}
