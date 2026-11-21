// std.net.ssh in process: a client and a server over loopback, for every
// key exchange, host key algorithm, cipher and MAC; every authentication
// method; exec, stdin, stderr, exit statuses and signals; terminals and
// window changes; flow control with more data than a window; rekeying;
// local and remote port forwarding; refused host keys and passwords. The
// keys were made by ssh-keygen (OpenSSH 9.6).
import std.net;
import std.net.ssh;

const HOST_ED25519 = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW\nQyNTUxOQAAACDjQ8EhwEr7wFZFKqH0t5n4NUf4PAIKIwanR6LPqeR/1gAAAJB/wmVDf8Jl\nQwAAAAtzc2gtZWQyNTUxOQAAACDjQ8EhwEr7wFZFKqH0t5n4NUf4PAIKIwanR6LPqeR/1g\nAAAEA2uGM8VfFifBP+74OAm4dzN286pXdzYOLQi/16wn1XgeNDwSHASvvAVkUqofS3mfg1\nR/g8AgojBqdHos+p5H/WAAAADGVkMjU1MTkgdGVzdAE=\n-----END OPENSSH PRIVATE KEY-----\n";
const HOST_ECDSA = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAaAAAABNlY2RzYS\n1zaGEyLW5pc3RwMjU2AAAACG5pc3RwMjU2AAAAQQQA7ezAca4OpacCnjtSgdJWlJLl4LsV\nIK8GoaE4kgJx7W8fSCmseBwLNTgCGRdFDLJzO2X//Qv9GHv6RjXYQeIYAAAAqJF1KquRdS\nqrAAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBADt7MBxrg6lpwKe\nO1KB0laUkuXguxUgrwahoTiSAnHtbx9IKax4HAs1OAIZF0UMsnM7Zf/9C/0Ye/pGNdhB4h\ngAAAAgS54NNoiDGHdHJcu4o/wsgk24qdD/+9YZQhfdfe22rlgAAAAKZWNkc2EgdGVzdAEC\nAwQFBg==\n-----END OPENSSH PRIVATE KEY-----\n";
const HOST_RSA = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAABFwAAAAdzc2gtcn\nNhAAAAAwEAAQAAAQEAmX4emXBhWwNa/+i7mYjj4V8mwnt2kJ/wpwGI6uL/5m501lPonSj+\njRwloUACkqit2cmi855JygXjksF5QFXo45ghcN+weVbCTlPE6MMgFc584UDPKvx2iQVCwK\nNwkW3JrREAftcoAYJ1HiYupRQbBWhlZQGASDeLcBrGV/MdyuLeiZ5HJU7OKwztA8XwnMaw\nvR9nu1518rGefi8TglNpqrAXKUkKSz0mBO3ZTd1sH1Gk8loQWykXM2kKxNwUgEARLBfLA5\nHkI+tiOlRb1cLtVHkLk3mHCAw+ha9y9CVDdE0vF68kpGyqFjO59tMj2xMEXx1kw+jOZH05\nwD1zFrCbDwAAA8Ad7+KqHe/iqgAAAAdzc2gtcnNhAAABAQCZfh6ZcGFbA1r/6LuZiOPhXy\nbCe3aQn/CnAYjq4v/mbnTWU+idKP6NHCWhQAKSqK3ZyaLznknKBeOSwXlAVejjmCFw37B5\nVsJOU8TowyAVznzhQM8q/HaJBULAo3CRbcmtEQB+1ygBgnUeJi6lFBsFaGVlAYBIN4twGs\nZX8x3K4t6JnkclTs4rDO0DxfCcxrC9H2e7XnXysZ5+LxOCU2mqsBcpSQpLPSYE7dlN3Wwf\nUaTyWhBbKRczaQrE3BSAQBEsF8sDkeQj62I6VFvVwu1UeQuTeYcIDD6Fr3L0JUN0TS8Xry\nSkbKoWM7n20yPbEwRfHWTD6M5kfTnAPXMWsJsPAAAAAwEAAQAAAQAy8GGMT3jnwPnSwvR7\nVCw4T6En2txyy7mMWxyKwzHk0dRxiqBAg+nSf7xXQsx3yoYDqICtM+NOKd0oB5BLUxd6bL\nLwaDQDWNEcOH25N4Ru6DuWb7ExFV7rQzUvhC4n/VT4XBObhKDwu1BN5KMHQuBiz44S0sg1\nb0WVuzUG3BaPjW4ntgsASw6y2Y8UzpNEEozOQcztttYdHrZalck8RLe+fNtZt+BlQXZaU7\n1dVUp9nwVG988lmuyLo+41ewTlsT2YipwZ9rAguA3ossehAInBR35Nd5ghVVXQ9EFrAt+B\nCxFhLv1RGoApSTskONf7sXhdJ+TTktLjd2YjdeGYFpW5AAAAgDvbZjA5t5IyCqyiMoTd/p\n6CFArq2HGI2i/9lieN72EAVU3cQJfa3ETLzUTBN95Mo3y87XydCyZBkfv8Ow7ctNuYK5y8\nVh5ehHDLUI4vvyoXdNw7fpUziHTrcCrDeSKlEzeav2dYPbpihBNm0O+a9DE/F/G/jtMbKu\nbNoK+j0VnYAAAAgQDUL8EcV4oFPUHFL7ElrZjuOyp9jmL99innME7ovLsukMrpfHY9qmWW\nr/nrFso6hBbBvL4G+dKGYgAQmudUdmZ2ZNbKH2oS0uG81LvRM+gV2ZxeuLOfLH+jau5c8w\nTrqJ29XE2n3LoDeAf9XHuzz3R3qp2+7uxz1dH64cRKsqVvuQAAAIEAuS/J0fB2Eg2xtXUK\nFjFBBIAmENFVv+RqJ68xCaG2kyQm5PZwSqh7kTGtCQV2Ahumk3QS7Y5Y5nztrCOY7Mf2sp\nYlPEchGf/xhu0eLDl8INdMPWa5YwGRaAwL2lrWOAE73anWreQSkIoD7JvlOip/3pQRdCHE\nohgjRFgLIKhzdQcAAAAIcnNhIHRlc3QBAgM=\n-----END OPENSSH PRIVATE KEY-----\n";
const USER_ED25519 = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW\nQyNTUxOQAAACCIUxoJPWgQ8jXL8Giuwf6nYOaE20dtF0ElGoWqafj6YwAAAJDmYzwH5mM8\nBwAAAAtzc2gtZWQyNTUxOQAAACCIUxoJPWgQ8jXL8Giuwf6nYOaE20dtF0ElGoWqafj6Yw\nAAAECrsPjXqLvNp7clF3W/cq8gVOE+Zzex3JCmiatmUS0VL4hTGgk9aBDyNcvwaK7B/qdg\n5oTbR20XQSUahapp+PpjAAAADHVzZXIgZWQyNTUxOQE=\n-----END OPENSSH PRIVATE KEY-----\n";
const USER_ECDSA = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAaAAAABNlY2RzYS\n1zaGEyLW5pc3RwMjU2AAAACG5pc3RwMjU2AAAAQQSTjmAtNoyiYlRUSm3iF4hx62vn/os7\nkSEEMvY0GXs/dY+MfhZ5qh0QbTurA1NbtmSqo4giG8onk3OCcz/qA//2AAAAqNViPsnVYj\n7JAAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBJOOYC02jKJiVFRK\nbeIXiHHra+f+izuRIQQy9jQZez91j4x+FnmqHRBtO6sDU1u2ZKqjiCIbyieTc4JzP+oD//\nYAAAAhAMAWdiOU+lU6Pr95fLS9K2/jtKgdL9FMO5GAll0752lmAAAACnVzZXIgZWNkc2EB\nAgMEBQ==\n-----END OPENSSH PRIVATE KEY-----\n";
const USER_RSA = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAABFwAAAAdzc2gtcn\nNhAAAAAwEAAQAAAQEAqgIAimfF4zeEX7oMCEWSR7/EMTH/cS4NBmUeb1Rf1qpV8hmLmAhn\nCDAIhfuv6qL9mjB6rLSGOgPN09RLbqLr526gTxYQMFvvj1YRSshGdnyr6ZwlAG9rQf9wsu\nitpGVFMSPl/b5bg7drl5O8OordoHyLzC6bN4syTmpi9k8qzq2CqgoD4sOBAUDRboeCwMax\nImNwedpGSQ0IlneuN015kZGP6Vu3R3T4BOWO8GqYaJOFtLXX45shSy75qahI89P7gSUuoh\njhsF0j7Vvm5/1EvqEOp4ATSWXbMnUDT3od7+lyGmnj/88/brZfb2RXCUOd5wi9+aH60/Uh\n1pWPafs7kQAAA8DIhRAMyIUQDAAAAAdzc2gtcnNhAAABAQCqAgCKZ8XjN4RfugwIRZJHv8\nQxMf9xLg0GZR5vVF/WqlXyGYuYCGcIMAiF+6/qov2aMHqstIY6A83T1EtuouvnbqBPFhAw\nW++PVhFKyEZ2fKvpnCUAb2tB/3Cy6K2kZUUxI+X9vluDt2uXk7w6it2gfIvMLps3izJOam\nL2TyrOrYKqCgPiw4EBQNFuh4LAxrEiY3B52kZJDQiWd643TXmRkY/pW7dHdPgE5Y7wapho\nk4W0tdfjmyFLLvmpqEjz0/uBJS6iGOGwXSPtW+bn/US+oQ6ngBNJZdsydQNPeh3v6XIaae\nP/zz9utl9vZFcJQ53nCL35ofrT9SHWlY9p+zuRAAAAAwEAAQAAAP8iiEWT14Bapuw8hY3s\nIDWWXV18oKtCUhhTNDb6ZikRcYgDpSy1tP84qokQrg8Nmg3pQ++nJQQexKcKYBTyZCWG3P\nGzHsgrCoGem9znU8b8SlahHRZnADrJLRm3PYwH2Io1cRVGdWQhXSB9qYSSX6Kk9qdu0gi1\nP5D4XKO9ZFdNo5tR1n4xa+A2eu/S1jarp6qIB+WvXZhPS2oDvpOSuIKCMUyG81JevEEQbP\nhygIIHWzkTAaKmgFIjAH1ovz/yFtedoIF5L67wmLbea/5QwFmKpVUMgIO3DBRqbYNIXUlP\nt0efNyN9qVOVgh6vZVTmv8DoDcoKMGsN4UIO/G+khsEAAACAHq5vfSgUVxS78dXEBc2q2b\nvY4hzwMOa8s8zZFmO7+1hjLmZYJlAkX3uipYgJrfXdDWx9/LqrkvHfsLZN5Oi8C1Wg37ci\n4Sb53tABKEsSR5DCgvez3mfl4O5m0lodSppW8wSZi5Az3Mhp9mlT/RyOf07376mCXiRD6l\n3IJdds8nQAAACBAO/ycdGnwk6U8qpatJKuMftCBOzqFxTZ2XXe8ynsdxIieM86ZPwqUjxg\nxFMYXY+yUmjEyueJjRy4puJIOqfAVBLoHR9VybMaF7Xy3d6AMbpgwhR9wA9/In21KTasn+\nJqRADOpMWSo8af5c/pqEEURriBy3kiIe4pF1gp+yxT9FYFAAAAgQC1YbaoO20qYLTM92Zy\nf4k09Y2if7MLpeYpz1o44f1hYcruXvd5iSmBjRc3i+DyaCdCM7Y29uuyqY7aR6V2Z/wHlr\nixQ/q3z/hc6w167fl/FAvn+VXbVkRgIi6c1LAL4yxg3QZMLidyrSqiQzIoL6rnF2sTJmBB\nn417NT9WJPsZHQAAAAh1c2VyIHJzYQECAwQ=\n-----END OPENSSH PRIVATE KEY-----\n";

fn key(str text) : ssh.PrivateKey { ssh.PrivateKey.parse(text).expect("key") }

fn hostKeys() : List<ssh.PrivateKey> { [key(HOST_ED25519), key(HOST_ECDSA), key(HOST_RSA)] }

fn userKeys() : List<ssh.PrivateKey> { [key(USER_ED25519), key(USER_ECDSA), key(USER_RSA)] }

fn pattern(int n) : List<u8> {
    var b = List<u8>.withCapacity(n);
    for i in 0..n { ref b.push(u8.wrap(i * 31 + (i >> 9))); }
    b
}

fn checksum(view List<u8> b) : int {
    var h = 0;
    for x in b { h = (h * 33 + int(x)) % 1000000007; }
    h
}

// handle serves the test's session commands.
fn handle(view ssh.Session s) {
    let ch = s.channel;
    if s.mode == "subsystem" {
        // "upper": echo the input in capitals until EOF
        var buf = List<u8>();
        loop {
            ref buf.clear();
            let n = (await ch.read(ref buf)).or(0);
            if n == 0 { break; }
            var up = List<u8>();
            for b in buf { ref up.push(b >= 97 && b <= 122 ? b - 32 : b); }
            let ignored = await ch.write(up);
        }
        return;
    }
    if s.mode == "shell" {
        let (cols, rows) = ch.ptySize();
        let ignored = await ch.writeText("pty {s.pty} {s.term} {cols}x{rows} lang={s.env("LANG") ?? "-"}\r\n");
        // report resizes and signals until the client says "bye"
        var buf = List<u8>();
        var seen = 0;
        loop {
            ref buf.clear();
            let n = (await ch.read(ref buf)).or(0);
            if n == 0 { break; }
            let (c2, r2) = ch.ptySize();
            if ch.resizes() != seen {
                seen = ch.resizes();
                let ignored2 = await ch.writeText("size {c2}x{r2}\r\n");
            }
            let sig = ch.takeSignal();
            if sig != null { let ignored3 = await ch.writeText("signal {sig}\r\n"); }
            var text = StrBuf.new();
            for b in buf { ref text.writeByte(b); }
            let line = text.str();
            let ignored4 = await ch.writeText("echo {line}\r\n");
            if line.contains("bye") { break; }
        }
        let ignored5 = await ch.exit(3);
        return;
    }
    let cmd = s.command;
    if cmd.startsWith("echo ") {
        let ignored = await ch.writeText(cmd.sub(5, cmd.len()).concat("\n"));
    } else if cmd == "cat" {
        var all = List<u8>();
        loop {
            let n = (await ch.read(ref all, 1048576)).or(0);
            if n == 0 { break; }
        }
        let ignored = await ch.write(all);
    } else if cmd == "err" {
        let ignored = await ch.writeText("to stdout\n");
        let ignored2 = await ch.writeStderrText("to stderr\n");
        let ignored3 = await ch.exit(7);
    } else if cmd == "kill" {
        let ignored = await ch.exitSignal("TERM", false, "terminated");
    } else if cmd.startsWith("big ") {
        let n = cmd.sub(4, cmd.len()).parseInt().or(0);
        let ignored = await ch.write(pattern(n));
    } else if cmd == "user" {
        let ignored = await ch.writeText(s.user);
    } else if cmd == "sleep" {
        let ignored = sleep(5.s);
    }
}

async fn login(int port, view ssh.Algorithms algs) : ssh.Client ! ssh.SshError {
    let c = await ssh.connect("127.0.0.1:{port}", ssh.Config { checkHostKey: ssh.acceptAnyHostKey, algorithms: algs })?;
    let r = await c.authPassword("ryan", "hunter2")?;
    if !r.success { return ssh.SshError.Auth("refused"); }
    c
}

fn main() : void ! ssh.SshError {
    let l = net.tcpListen("127.0.0.1:0")?;
    let port = l.port();
    // callbacks capture by reference: what they use lives in main
    var cfg = ssh.ServerConfig.new(hostKeys());
    let users = userKeys();
    var authorized = List<ssh.PublicKey>();
    for k in users { ref authorized.push(k.publicKey()); }
    ref cfg.onPassword((str u, str p) => u == "ryan" && p == "hunter2");
    ref cfg.onPublicKey((str u, ssh.PublicKey k) => u == "ryan" && authorized.any(a => a.equals(k)));
    ref cfg.onKeyboardInteractive("login", "two questions", [ssh.Prompt { text: "Password: ", echo: false }, ssh.Prompt { text: "Code: ", echo: true }], (str u, List<str> a) => a[0] == "hunter2" && a[1] == "42");
    ref cfg.onSession(handle);
    ref cfg.onDirectTcpip((str h, int p) => h == "127.0.0.1");
    ref cfg.onTcpipForward((str a, int p) => true);
    cfg.banner = "welcome\n";
    let server = spawn ssh.serve(l, cfg);

    // every key exchange, host key algorithm, cipher and MAC
    let kexes = ["curve25519-sha256", "curve25519-sha256@libssh.org", "ecdh-sha2-nistp256"];
    let hostAlgs = ["ssh-ed25519", "ecdsa-sha2-nistp256", "rsa-sha2-512", "rsa-sha2-256", "ssh-rsa"];
    let aeads = ["chacha20-poly1305@openssh.com", "aes128-gcm@openssh.com", "aes256-gcm@openssh.com"];
    let ctrs = ["aes128-ctr", "aes192-ctr", "aes256-ctr"];
    let macs = ["hmac-sha2-256", "hmac-sha2-512", "hmac-sha2-256-etm@openssh.com", "hmac-sha2-512-etm@openssh.com", "hmac-sha1", "hmac-sha1-etm@openssh.com"];
    var suites = List<(str, str)>();
    for a in aeads { ref suites.push((a, "hmac-sha2-256")); }
    for c in ctrs { for m in macs { ref suites.push((c, m)); } }
    for kex in kexes {
        for hk in hostAlgs {
            var ok = 0;
            for suite in suites {
                let (cipher, mac) = suite;
                let algs = ssh.Algorithms { kex: [kex], hostKeys: [hk], ciphers: [cipher], macs: [mac] };
                let c = await login(port, algs)?;
                let got = c.algorithms();
                let out = await c.exec("echo {kex} {hk} {cipher}")?;
                if got.kex == kex && got.hostKey == hk && got.encC2S == cipher && out.stdout == "{kex} {hk} {cipher}\n" && out.status == 0 {
                    ok += 1;
                } else {
                    print("FAIL {kex} {hk} {cipher} {mac}: {got.kex} {got.hostKey} {got.encC2S} {got.macC2S} {out.stdout}");
                }
                c.close();
            }
            print("{kex} {hk}: {ok} of {suites.len()} cipher suites");
        }
    }

    // the host key callback sees the server's key; refusing it ends the handshake
    let edHost = key(HOST_ED25519).publicKey();
    let trustEd = (str h, int p, ssh.PublicKey k) => k.equals(edHost);
    let c1 = await ssh.connect("127.0.0.1:{port}", ssh.Config { checkHostKey: trustEd, algorithms: ssh.Algorithms { hostKeys: ["ssh-ed25519"] } })?;
    let seen = c1.hostKey()?;
    print("trusted host key {seen.fingerprint() == edHost.fingerprint()} server {c1.serverVersion()}");
    c1.close();
    match await ssh.connect("127.0.0.1:{port}", ssh.Config { checkHostKey: trustEd, algorithms: ssh.Algorithms { hostKeys: ["ecdsa-sha2-nistp256"] } }) {
        Ok(c) => print("an untrusted host key was accepted"),
        Err(e) => print("untrusted host key: {e.message()}"),
    }

    // authentication methods
    let c2 = await ssh.connect("127.0.0.1:{port}", ssh.Config { checkHostKey: ssh.acceptAnyHostKey })?;
    let none = await c2.authNone("ryan")?;
    print("none: {none.success} methods {none.methods.asSlice().join(",")} banner {c2.banner().trim()}");
    let bad = await c2.authPassword("ryan", "wrong")?;
    print("wrong password: {bad.success}");
    let kbd = await c2.authKeyboardInteractive("ryan", (str name, str instr, List<ssh.Prompt> ps) => {
        var a = List<str>();
        for p in ps { ref a.push(p.text == "Code: " ? "42" : "hunter2"); }
        a
    })?;
    print("keyboard-interactive: {kbd.success}, as {(await c2.exec("user")?).stdout}");
    c2.close();
    for k in userKeys() {
        let c3 = await ssh.connect("127.0.0.1:{port}", ssh.Config { checkHostKey: ssh.acceptAnyHostKey })?;
        let r = await c3.authPublicKey("ryan", k)?;
        print("publickey {k.publicKey().algorithm()}: {r.success} (server-sig-algs {c3.serverSigAlgorithms().len()})");
        c3.close();
    }
    let stranger = ssh.PrivateKey.generateEd25519()?;
    let c4 = await ssh.connect("127.0.0.1:{port}", ssh.Config { checkHostKey: ssh.acceptAnyHostKey })?;
    print("unknown key: {(await c4.authPublicKey("ryan", stranger)?).success}");
    match await c4.openSession() {
        Ok(ch) => print("a session before authentication"),
        Err(e) => print("before authentication: {e.message()}"),
    }
    c4.close();

    let c = await login(port, ssh.Algorithms {})?;

    // stdin, stdout, stderr and exit statuses
    var ch = await c.openSession()?;
    await ch.exec("cat")?;
    await ch.writeText("hello ")?;
    await ch.writeText("over ssh")?;
    await ch.eof()?;
    let echoed = await ch.readAll()?;
    let st = await ch.wait()?;
    print("cat: {strOf(echoed)} status {st.status}");
    let err = await c.exec("err")?;
    print("err: out {err.stdout.trim()} err {err.stderr.trim()} status {err.status} success {err.success()}");
    let killed = await c.exec("kill")?;
    print("kill: status {killed.status} signal {killed.signal}");

    // more data than the windows hold, both ways
    let big = await c.exec("big 10000000")?;
    print("big: {big.stdout.len()} bytes, intact {checksum(big.stdout.bytes()) == checksum(pattern(10000000))}");
    var up = await c.openSession()?;
    await up.exec("cat")?;
    let data = pattern(6000000);
    let writer = spawn writeAndEof(up, data);
    let back = await up.readAll()?;
    await writer?;
    print("cat 6000000: {back.len()} bytes back, intact {checksum(back) == checksum(data)}");

    // a terminal: pty-req, env, shell, window-change, signal
    var term = await c.openSession()?;
    await term.requestPty("xterm-256color", 120, 40)?;
    match await term.setEnv("LANG", "C.UTF-8") {
        Ok(v) => {},
        Err(e) => print("env refused: {e.message()}"),
    }
    await term.shell()?;
    var screen = List<u8>();
    await term.read(ref screen)?;
    await term.resize(100, 30)?;
    await term.writeText("one")?;
    await readUntil(term, ref screen, "echo one");
    await term.signal("INT")?;
    await term.writeText("bye")?;
    await readUntil(term, ref screen, "echo bye");
    let tst = await term.wait()?;
    print("terminal:");
    for line in strOf(screen).split("\r\n") { if !line.isEmpty() { print("  {line}"); } }
    print("  exit {tst.status}");

    // a subsystem
    var sub = await c.openSession()?;
    await sub.subsystem("upper")?;
    await sub.writeText("subsystem data")?;
    await sub.eof()?;
    print("subsystem: {strOf(await sub.readAll()?)}");

    // refused requests and channels
    var ref1 = await c.openSession()?;
    await ref1.exec("sleep")?;
    match await ref1.exec("echo twice") {
        Ok(v) => print("a second exec was taken"),
        Err(e) => print("second exec: {e.message()}"),
    }
    let ignored = await ref1.close();
    match await c.openDirectTcpip("10.0.0.1", 80) {
        Ok(x) => print("a forbidden direct-tcpip was opened"),
        Err(e) => print("forbidden direct-tcpip: {e.message()}"),
    }

    // a rekey in the middle, then a forced one by volume
    await c.rekey()?;
    print("after rekey: {(await c.exec("echo still here")?).stdout.trim()}");
    let small = await ssh.connect("127.0.0.1:{port}", ssh.Config { checkHostKey: ssh.acceptAnyHostKey, rekeyBytes: 100000 })?;
    let ra = await small.authPassword("ryan", "hunter2")?;
    let many = await small.exec("big 3000000")?;
    print("rekeyed every 100 kB: {many.stdout.len()} bytes intact {checksum(many.stdout.bytes()) == checksum(pattern(3000000))}");
    small.close();

    // local forwarding (ssh -L) to an echo server
    let echo = net.tcpListen("127.0.0.1:0")?;
    let echoTask = spawn echoServer(echo);
    let local = net.tcpListen("127.0.0.1:0")?;
    let fwd = spawn c.forwardLocal(local, "127.0.0.1", echo.port());
    for i in 0..3 {
        let s = await net.tcpConnect("127.0.0.1:{local.port()}")?;
        await s.writeText("ping {i}\n")?;
        print("local forward: {await s.readLine()?}");
        s.close();
    }
    var direct = await c.openDirectTcpip("127.0.0.1", echo.port())?;
    await direct.writeText("direct\n")?;
    var dbuf = List<u8>();
    await readUntil(direct, ref dbuf, "\n");
    print("direct-tcpip: {strOf(dbuf).trim()}");
    let ignored2 = await direct.close();
    fwd.cancel();

    // remote forwarding (ssh -R): the server listens, the client connects
    // what arrives to the echo server
    let rport = await c.requestRemoteForward("127.0.0.1", 0)?;
    print("remote forward port chosen {rport > 0}");
    let rfwd = spawn c.serveRemoteForward("127.0.0.1:{echo.port()}");
    for i in 0..2 {
        let s = await net.tcpConnect("127.0.0.1:{rport}")?;
        await s.writeText("remote {i}\n")?;
        print("remote forward: {await s.readLine()?}");
        s.close();
    }
    rfwd.cancel();
    let stopped = await rfwd;
    await c.cancelRemoteForward("127.0.0.1", rport)?;
    // the server's listening task notices within its 200 ms accept slice
    let slept = sleep(500.ms);
    match await net.tcpConnect("127.0.0.1:{rport}", 1.s) {
        Ok(s) => print("the cancelled forward still listens"),
        Err(e) => print("cancelled forward: closed"),
    }

    // a command that outlives its timeout
    match await c.exec("sleep", 200.ms) {
        Ok(o) => print("sleep finished"),
        Err(e) => print("sleep: {e.message()}"),
    }

    // a writer waiting on a full window ends when the connection closes
    let c5 = await login(port, ssh.Algorithms {})?;
    var stuck = await c5.openSession()?;
    await stuck.exec("sleep")?;
    let w = spawn writeAndEof(stuck, pattern(8000000));
    let waited = sleep(300.ms);
    print("writer blocked: {!w.done()}");
    c5.close();
    match await w {
        Ok(v) => print("the blocked writer finished"),
        Err(e) => print("blocked writer: {e.message()}"),
    }

    c.close();
    match await c.exec("echo closed") {
        Ok(o) => print("exec after close"),
        Err(e) => print("after close: {e.message()}"),
    }
    echoTask.cancel();
    server.cancel();
}

async fn writeAndEof(ssh.Channel ch, List<u8> data) : void ! ssh.SshError {
    await ch.write(data)?;
    await ch.eof()
}

async fn readUntil(ssh.Channel ch, ref List<u8> buf, str want) {
    var tries = 0;
    while !strOf(buf).contains(want) && tries < 1000 {
        let n = (await ch.read(ref buf)).or(0);
        if n == 0 { return; }
        tries += 1;
    }
}

fn strOf(view List<u8> b) : str {
    var s = StrBuf.new();
    for x in b { ref s.writeByte(x); }
    ref s.take()
}

async fn echoServer(net.Listener l) {
    var conns = List<Task<void>>();
    loop {
        let s = match await l.accept() {
            Ok(x) => x,
            Err(e) => { return; },
        };
        ref conns.push(spawn echoConn(s));
    }
}

async fn echoConn(net.Stream s) {
    loop {
        let line = match await s.readLine() {
            Ok(x) => x,
            Err(e) => { return; },
        };
        let ignored = await s.writeText("echo {line}\n");
    }
}
