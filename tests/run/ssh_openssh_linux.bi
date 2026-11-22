// std.net.ssh and std.net.ssh.sftp against OpenSSH, both ways: this
// client against a throwaway sshd (its own config, keys and port), and
// OpenSSH's ssh and sftp against this server. Every key exchange, host
// key algorithm and cipher suite, each kind of user key, an agent,
// password and keyboard-interactive logins, exec, stdin, exit statuses
// and signals, terminals, environment, port forwarding both ways,
// keepalives, rekeying and SFTP. When sshd, ssh, sftp or ssh-keygen are
// missing (or sshd will not start) the test says so on stderr and passes,
// and when sshd refuses the account (a locked root) only OpenSSH's client
// is tried;
// what it checks goes to stderr too, and a failed check fails the run.
import std.io.fs;
import std.net;
import std.net.ssh;
import std.net.ssh.sftp;
import std.os;
import std.os.process;

enum TestError {
    from ssh.SshError,
    from sftp.SftpError,
    from net.NetError,
}

impl TestError {
    fn message(view self) : str {
        match self {
            SshError(e) => e.message(),
            SftpError(e) => e.message(),
            NetError(e) => "{e}",
        }
    }
}

// note prints progress to stderr only when BISMUTH_TEST_VERBOSE is set: the
// test runner compares stderr too, and what is skipped or passes differs
// between machines. Failures always print.
fn note(str line) {
    if os.env("BISMUTH_TEST_VERBOSE") != null { eprint(line); }
}

struct Run {
    int checks = 0;
    int failures = 0;
}

fn check(ref Run r, bool ok, str what) {
    r.checks += 1;
    if ok {
        note("ok    {what}");
    } else {
        r.failures += 1;
        eprint("FAIL  {what}");
    }
}

fn sh(view List<str> argv) : str {
    match process.run(argv) {
        Ok(o) => o.stdout.trim(),
        Err(e) => "",
    }
}

fn which(str name) : str { sh(["sh", "-c", "command -v {name}"]) }

fn pattern(int n) : List<u8> {
    var b = List<u8>.withCapacity(n);
    for i in 0..n { ref b.push(u8.wrap(i * 7 + (i >> 10))); }
    b
}

fn same(view List<u8> a, view List<u8> b) : bool {
    if a.len() != b.len() { return false; }
    for i in 0..a.len() { if a[i] != b[i] { return false; } }
    true
}

fn strOf(view List<u8> b) : str {
    var s = StrBuf.new();
    for x in b { ref s.writeByte(x); }
    ref s.take()
}

fn freePort() : int {
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let p = l.port();
    l.close();
    p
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

fn main() {
    let sshd = fs.exists("/usr/sbin/sshd") ? "/usr/sbin/sshd" : which("sshd");
    let sshBin = which("ssh");
    let sftpBin = which("sftp");
    let keygen = which("ssh-keygen");
    if sshd.isEmpty() || sshBin.isEmpty() || sftpBin.isEmpty() || keygen.isEmpty() {
        note("skipped: OpenSSH (sshd, ssh, sftp, ssh-keygen) is not installed");
        print("openssh interop: done");
        return;
    }
    let dir = sh(["mktemp", "-d"]);
    if dir.isEmpty() {
        note("skipped: no temporary directory");
        print("openssh interop: done");
        return;
    }
    var r = Run {};
    match interop(ref r, dir, sshd, sshBin, sftpBin, keygen) {
        Ok(v) => {},
        Err(e) => check(ref r, false, "unexpected error: {e.message()}"),
    }
    let ignored = process.run(["rm", "-rf", dir]);
    if r.failures > 0 {
        eprint("{r.failures} of {r.checks} checks failed");
        os.exit(1);
    }
    note("{r.checks} checks passed");
    print("openssh interop: done");
}

fn interop(ref Run r, str dir, str sshd, str sshBin, str sftpBin, str keygen) : void ! TestError {
    for t in ["ed25519", "ecdsa", "rsa"] {
        let ignored = process.run([keygen, "-q", "-t", t, "-N", "", "-C", "host {t}", "-f", "{dir}/host_{t}"]);
        let ignored2 = process.run([keygen, "-q", "-t", t, "-N", "", "-C", "user {t}", "-f", "{dir}/user_{t}"]);
    }
    var auth = "";
    for t in ["ed25519", "ecdsa", "rsa"] { auth = auth.concat(fs.readText("{dir}/user_{t}.pub").or("")); }
    let ignored3 = fs.write("{dir}/authorized_keys", auth);
    let user = sh(["id", "-un"]);
    let port = freePort();
    let config = "Port {port}\nListenAddress 127.0.0.1\nHostKey {dir}/host_ed25519\nHostKey {dir}/host_ecdsa\nHostKey {dir}/host_rsa\nPidFile {dir}/sshd.pid\nAuthorizedKeysFile {dir}/authorized_keys\nStrictModes no\nUsePAM no\nPermitRootLogin yes\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nSubsystem sftp internal-sftp\nAllowTcpForwarding yes\nAcceptEnv LC_TEST\nRekeyLimit 1M\nClientAliveInterval 1\nLogLevel ERROR\n";
    let ignored4 = fs.write("{dir}/sshd_config", config);
    let ignored5 = process.run(["mkdir", "-p", "/run/sshd"]);
    let child = match process.start([sshd, "-D", "-e", "-f", "{dir}/sshd_config"], process.Options { stdout: .discard, stderr: .discard }) {
        Ok(c) => c,
        Err(e) => {
            note("skipped: sshd does not start ({e})");
            return;
        },
    };
    var up = false;
    for i in 0..100 {
        match await net.tcpConnect("127.0.0.1:{port}", 1.s) {
            Ok(s) => {
                s.close();
                up = true;
                break;
            },
            Err(e) => { let ignored6 = sleep(50.ms); },
        }
    }
    if !up {
        note("skipped: sshd is not listening");
        let ignored7 = child.kill();
        return;
    }
    // sshd refuses every login to a locked account (root with no
    // password, as CI runners often run) when PAM is off: then only
    // OpenSSH's client is tried against this server
    if !(await sshdAccepts(dir, port, user)?) {
        note("skipped against sshd: it refuses {user} (a locked account?)");
        let ignored8 = child.kill();
        let ignored9 = child.wait();
        return againstOpenssh(ref r, dir, sshBin, sftpBin, user);
    }
    let res = againstSshd(ref r, dir, port, user);
    let ignored8 = child.kill();
    let ignored9 = child.wait();
    res?;
    againstOpenssh(ref r, dir, sshBin, sftpBin, user)
}

// sshdAccepts reports whether sshd lets user in with an authorized key.
async fn sshdAccepts(str dir, int port, str user) : bool ! TestError {
    let anyHost = (str h, int p, ssh.PublicKey k) => true;
    let c = await ssh.connect("127.0.0.1:{port}", ssh.Config { checkHostKey: anyHost })?;
    let a = await c.authPublicKey(user, ssh.PrivateKey.load("{dir}/user_ed25519")?)?;
    a.success
}

// againstSshd runs this client against OpenSSH's server.
fn againstSshd(ref Run r, str dir, int port, str user) : void ! TestError {
    let addr = "127.0.0.1:{port}";
    // the server's keys, as known_hosts lines (hashed, as we write them)
    var kh = "";
    for t in ["ed25519", "ecdsa", "rsa"] {
        let k = ssh.PublicKey.parse(fs.readText("{dir}/host_{t}.pub").or(""))?;
        kh = kh.concat(ssh.knownHostsLine("127.0.0.1", port, k, true)).concat("\n");
    }
    let known = ssh.parseKnownHosts(kh);
    let trust = (str h, int p, ssh.PublicKey k) => match known.check(h, p, k) { Known => true, _ => false };
    let userKey = ssh.PrivateKey.load("{dir}/user_ed25519")?;
    let cfg = ssh.Config { checkHostKey: trust };

    for kex in ["curve25519-sha256", "curve25519-sha256@libssh.org", "ecdh-sha2-nistp256"] {
        for hk in ["ssh-ed25519", "ecdsa-sha2-nistp256", "rsa-sha2-512", "rsa-sha2-256"] {
            let c = await ssh.connect(addr, ssh.Config { checkHostKey: trust, algorithms: ssh.Algorithms { kex: [kex], hostKeys: [hk] } })?;
            let a = await c.authPublicKey(user, userKey)?;
            let o = await c.exec("echo {kex} {hk}")?;
            check(ref r, a.success && o.stdout == "{kex} {hk}\n" && c.algorithms().kex == kex && c.algorithms().hostKey == hk, "sshd: {kex} with {hk}");
            c.close();
        }
    }
    let suites = [
        ("chacha20-poly1305@openssh.com", ""), ("aes128-gcm@openssh.com", ""), ("aes256-gcm@openssh.com", ""),
        ("aes128-ctr", "hmac-sha2-256"), ("aes192-ctr", "hmac-sha2-512"), ("aes256-ctr", "hmac-sha1"),
        ("aes128-ctr", "hmac-sha2-256-etm@openssh.com"), ("aes256-ctr", "hmac-sha2-512-etm@openssh.com"), ("aes192-ctr", "hmac-sha1-etm@openssh.com"),
    ];
    for su in suites {
        let (ci, ma) = su;
        var macs = List<str>();
        if !ma.isEmpty() { ref macs.push(ma); }
        let c = await ssh.connect(addr, ssh.Config { checkHostKey: trust, algorithms: ssh.Algorithms { ciphers: [ci], macs: macs } })?;
        let a = await c.authPublicKey(user, userKey)?;
        let o = await c.exec("head -c 300000 /dev/zero | wc -c")?;
        check(ref r, a.success && o.stdout.trim() == "300000" && c.algorithms().encS2C == ci, "sshd: {ci} {ma}");
        c.close();
    }

    // user keys, and a refused one
    for t in ["ed25519", "ecdsa", "rsa"] {
        let c = await ssh.connect(addr, cfg)?;
        let a = await c.authPublicKey(user, ssh.PrivateKey.load("{dir}/user_{t}")?)?;
        check(ref r, a.success, "sshd: publickey {t} (server-sig-algs: {c.serverSigAlgorithms().len() > 0})");
        c.close();
    }
    let c0 = await ssh.connect(addr, cfg)?;
    let none = await c0.authNone(user)?;
    let stranger = await c0.authPublicKey(user, ssh.PrivateKey.generateEd25519()?)?;
    check(ref r, !none.success && !stranger.success && ssh.hasName(stranger.methods, "publickey"), "sshd: none and an unknown key refused ({stranger.methods.asSlice().join(",")})");
    c0.close();

    // through ssh-agent
    let agentBin = which("ssh-agent");
    if !agentBin.isEmpty() {
        let sock = "{dir}/agent.sock";
        let started = sh([agentBin, "-a", sock]);
        var opts = process.Options { stdout: .pipe, stderr: .pipe };
        ref opts.setEnv("SSH_AUTH_SOCK", sock);
        let added = process.run(["ssh-add", "{dir}/user_rsa"], opts);
        var agent = ssh.connectAgent(sock)?;
        let ids = agent.identities()?;
        let c = await ssh.connect(addr, cfg)?;
        let a = await c.authAgent(user, agent)?;
        check(ref r, ids.len() == 1 && a.success, "sshd: publickey through ssh-agent ({ids.len()} key)");
        c.close();
        ref agent.close();
        let pidAt = started.find("SSH_AGENT_PID=");
        if pidAt != null {
            let rest = started.sub(pidAt + 14, started.len());
            let pid = rest.sub(0, rest.find(";") ?? rest.len());
            let ignored = process.run(["kill", pid]);
        }
    }

    let c = await ssh.connect(addr, ssh.Config { checkHostKey: trust, keepalive: 100.ms })?;
    let a = await c.authPublicKey(user, userKey)?;
    check(ref r, a.success, "sshd: logged in with keepalives on");

    // exec: output, errors, exit status
    let o = await c.exec("echo out; echo err >&2; exit 3")?;
    check(ref r, o.stdout == "out\n" && o.stderr == "err\n" && o.status == 3, "sshd: exec stdout, stderr and status");
    var ch = await c.openSession()?;
    await ch.exec("cat")?;
    let data = pattern(3000000);
    await ch.write(data)?;
    await ch.eof()?;
    let back = await ch.readAll()?;
    let st = await ch.wait()?;
    check(ref r, same(back, data) && st.status == 0, "sshd: 3 MB through cat");
    var sig = await c.openSession()?;
    await sig.exec("sleep 20")?;
    let slept = sleep(200.ms);
    await sig.signal("TERM")?;
    // sshd delivers signals only in some setups (with privilege
    // separation, never to subsystems); either way the session goes on
    // and closing the channel hangs the command up
    match await sig.wait(2.s) {
        Ok(ss) => check(ref r, ss.signal == "TERM", "sshd: a signal ends a command (exit-signal {ss.signal})"),
        Err(e) => {
            await sig.close()?;
            check(ref r, (await c.exec("echo after")?).stdout == "after\n", "sshd: a signal the server ignores, then the channel closed");
        },
    }

    // a terminal and an environment variable
    var term = await c.openSession()?;
    await term.requestPty("xterm-256color", 100, 30)?;
    await term.setEnv("LC_TEST", "from-bismuth")?;
    await term.exec("stty size; echo $TERM $LC_TEST; tty")?;
    let tout = strOf(await term.readAll()?);
    check(ref r, tout.contains("30 100") && tout.contains("xterm-256color from-bismuth") && tout.contains("/dev/pts/"), "sshd: pty-req, env and exec in a terminal");
    match await (await c.openSession()?).setEnv("NOT_ACCEPTED", "x") {
        Ok(v) => check(ref r, false, "sshd: an env the server does not accept"),
        Err(e) => check(ref r, true, "sshd: refused env ({e.message()})"),
    }

    // forwarding both ways, to an echo server
    let echo = net.tcpListen("127.0.0.1:0")?;
    let echoTask = spawn echoServer(echo);
    var direct = await c.openDirectTcpip("127.0.0.1", echo.port())?;
    await direct.writeText("direct\n")?;
    var dbuf = List<u8>();
    while !strOf(dbuf).contains("\n") { if await direct.read(ref dbuf)? == 0 { break; } }
    check(ref r, strOf(dbuf) == "echo direct\n", "sshd: direct-tcpip");
    let ignored = await direct.close();
    let local = net.tcpListen("127.0.0.1:0")?;
    let fwd = spawn c.forwardLocal(local, "127.0.0.1", echo.port());
    let ls = await net.tcpConnect("127.0.0.1:{local.port()}")?;
    await ls.writeText("local\n")?;
    check(ref r, await ls.readLine()? == "echo local", "sshd: local forward");
    ls.close();
    fwd.cancel();
    let rport = await c.requestRemoteForward("127.0.0.1", 0)?;
    let rfwd = spawn c.serveRemoteForward("127.0.0.1:{echo.port()}");
    let rs = await net.tcpConnect("127.0.0.1:{rport}")?;
    await rs.writeText("remote\n")?;
    check(ref r, await rs.readLine()? == "echo remote", "sshd: remote forward on port {rport > 0}");
    rs.close();
    rfwd.cancel();
    let stopped = await rfwd;
    await c.cancelRemoteForward("127.0.0.1", rport)?;
    check(ref r, true, "sshd: cancel-tcpip-forward");

    // keepalives both ways keep a quiet connection (sshd asks every
    // second), and rekeying (sshd also rekeys after every 1 MB)
    let quiet = sleep(2500.ms);
    await c.rekey()?;
    check(ref r, (await c.exec("echo alive")?).stdout == "alive\n", "sshd: alive after quiet keepalives and a rekey");
    let small = await ssh.connect(addr, ssh.Config { checkHostKey: trust, rekeyBytes: 200000 })?;
    let sa = await small.authPublicKey(user, userKey)?;
    let big = await small.exec("head -c 4000000 /dev/zero | tr '\\0' 'x'")?;
    check(ref r, big.stdout.len() == 4000000, "sshd: rekeyed every 200 kB");
    small.close();

    // SFTP against internal-sftp
    let f = await sftp.open(c)?;
    let base = "{dir}/sftp";
    await f.mkdir(base)?;
    let fdata = pattern(2500000);
    await f.write("{base}/a.bin", fdata)?;
    check(ref r, same(await f.read("{base}/a.bin")?, fdata), "sftp: 2.5 MB written and read back");
    check(ref r, same(fs.read("{base}/a.bin").or(List<u8>()), fdata), "sftp: the file on disk");
    check(ref r, (await f.stat("{base}/a.bin")?).size == 2500000, "sftp: stat");
    await f.symlink("a.bin", "{base}/link")?;
    check(ref r, await f.readlink("{base}/link")? == "a.bin" && (await f.lstat("{base}/link")?).isSymlink(), "sftp: symlink and readlink");
    await f.writeText("{base}/b.txt", "b")?;
    await f.posixRename("{base}/b.txt", "{base}/a.bin")?;
    check(ref r, await f.readText("{base}/a.bin")? == "b", "sftp: posix-rename over a file");
    let entries = await f.readDir(base)?;
    check(ref r, entries.len() == 2, "sftp: readdir ({entries.len()} names)");
    check(ref r, await f.realpath("{base}/../sftp/.")? == base, "sftp: realpath");
    await f.remove("{base}/link")?;
    await f.remove("{base}/a.bin")?;
    await f.rmdir(base)?;
    check(ref r, !(await f.exists(base)?), "sftp: remove and rmdir");
    await f.close()?;
    c.close();
    echoTask.cancel();
}

// handle serves OpenSSH's sessions: SFTP from root, cat, exit N, a
// terminal's description, and anything else echoed back.
fn handle(view ssh.Session s, str root) {
    let ch = s.channel;
    if s.mode == "subsystem" && s.command == "sftp" {
        let ignored = await sftp.serve(ch, root, sftp.ServeOptions { symlinks: true });
        return;
    }
    let cmd = s.command;
    if cmd == "cat" {
        var all = List<u8>();
        loop { if (await ch.read(ref all, 1048576)).or(0) == 0 { break; } }
        let ignored = await ch.write(all);
    } else if cmd.startsWith("exit ") {
        let ignored = await ch.exit(cmd.sub(5, cmd.len()).parseInt().or(1));
    } else if s.mode == "shell" || s.pty {
        let ignored = await ch.writeText("pty {s.pty} {s.term}\r\n");
    } else {
        let ignored = await ch.writeText("ran {cmd}\n");
    }
}

// againstOpenssh runs OpenSSH's ssh and sftp against this server.
fn againstOpenssh(ref Run r, str dir, str sshBin, str sftpBin, str user) : void ! TestError {
    var keys = List<ssh.PrivateKey>();
    for t in ["ed25519", "ecdsa", "rsa"] { ref keys.push(ssh.PrivateKey.load("{dir}/host_{t}")?); }
    let authorized = ssh.parseAuthorizedKeys(fs.readText("{dir}/authorized_keys").or(""));
    var cfg = ssh.ServerConfig.new(keys);
    ref cfg.onPublicKey((str u, ssh.PublicKey k) => ssh.isAuthorized(authorized, k));
    ref cfg.onPassword((str u, str p) => p == "secret");
    ref cfg.onKeyboardInteractive("", "", [ssh.Prompt { text: "Password: ", echo: false }], (str u, List<str> a) => a[0] == "secret");
    let root = "{dir}/served";
    let ignored = fs.makeDir(root);
    ref cfg.onSession((view ssh.Session s) => handle(s, root));
    ref cfg.onDirectTcpip((str h, int p) => h == "127.0.0.1");
    let l = net.tcpListen("127.0.0.1:0")?;
    let port = l.port();
    let server = spawn ssh.serve(l, cfg);
    // a known_hosts OpenSSH reads, written by knownHostsLine
    var kh = "";
    for k in keys { kh = kh.concat(ssh.knownHostsLine("127.0.0.1", port, k.publicKey(), true)).concat("\n"); }
    let ignored2 = fs.write("{dir}/known_hosts", kh);
    let List<str> base = ["-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "UserKnownHostsFile={dir}/known_hosts", "-o", "LogLevel=ERROR", "-p", "{port}"];
    let runSsh = (List<str> extra, str cmd) => {
        var List<str> argv = [sshBin];
        ref argv.append(base);
        ref argv.append(extra);
        ref argv.push("{user}@127.0.0.1");
        if !cmd.isEmpty() { ref argv.push(cmd); }
        process.run(argv)
    };
    let List<str> key = ["-i", "{dir}/user_ed25519", "-o", "IdentitiesOnly=yes"];

    for kex in ["curve25519-sha256", "curve25519-sha256@libssh.org", "ecdh-sha2-nistp256"] {
        for hk in ["ssh-ed25519", "ecdsa-sha2-nistp256", "rsa-sha2-512", "rsa-sha2-256"] {
            var extra = key.clone();
            ref extra.append(["-o", "KexAlgorithms={kex}", "-o", "HostKeyAlgorithms={hk}"]);
            let o = runSsh(extra, "hello");
            check(ref r, o.isOk() && o.unwrap().stdout == "ran hello\n", "ssh -> server: {kex} with {hk}");
        }
    }
    for ci in ["chacha20-poly1305@openssh.com", "aes128-gcm@openssh.com", "aes256-gcm@openssh.com", "aes128-ctr", "aes192-ctr", "aes256-ctr"] {
        for ma in ["hmac-sha2-256-etm@openssh.com", "hmac-sha2-512", "hmac-sha1"] {
            if !ci.contains("ctr") && ma != "hmac-sha2-256-etm@openssh.com" { continue; }
            var extra = key.clone();
            ref extra.append(["-o", "Ciphers={ci}", "-o", "MACs={ma}"]);
            let o = runSsh(extra, "suite");
            check(ref r, o.isOk() && o.unwrap().stdout == "ran suite\n", "ssh -> server: {ci} {ma}");
        }
    }
    for t in ["ecdsa", "rsa"] {
        let o = runSsh(["-i", "{dir}/user_{t}", "-o", "IdentitiesOnly=yes"], "key");
        check(ref r, o.isOk() && o.unwrap().stdout == "ran key\n", "ssh -> server: publickey {t}");
    }
    let askpass = "{dir}/askpass.sh";
    let ignored3 = fs.write(askpass, "#!/bin/sh\necho secret\n");
    let ignored4 = process.run(["chmod", "+x", askpass]);
    for method in ["password", "keyboard-interactive"] {
        var List<str> argv = [sshBin, "-o", "StrictHostKeyChecking=yes", "-o", "UserKnownHostsFile={dir}/known_hosts", "-o", "LogLevel=ERROR", "-p", "{port}", "-o", "PreferredAuthentications={method}", "-o", "PubkeyAuthentication=no", "{user}@127.0.0.1", "pw"];
        var opts = process.Options { stdin: .discard, stdout: .pipe, stderr: .pipe };
        ref opts.setEnv("SSH_ASKPASS", askpass);
        ref opts.setEnv("SSH_ASKPASS_REQUIRE", "force");
        ref opts.setEnv("DISPLAY", ":0");
        let o = process.run(argv, opts);
        check(ref r, o.isOk() && o.unwrap().stdout == "ran pw\n", "ssh -> server: {method}");
    }
    let ex = runSsh(key, "exit 5");
    check(ref r, ex.isOk() && (ex.unwrap().status.code ?? -1) == 5, "ssh -> server: exit status");
    var tt = key.clone();
    ref tt.push("-tt");
    let pt = runSsh(tt, "term");
    check(ref r, pt.isOk() && pt.unwrap().stdout.contains("pty true"), "ssh -> server: ssh -tt asks for a terminal");
    var List<str> catArgv = [sshBin];
    ref catArgv.append(base);
    ref catArgv.append(key);
    // OpenSSH rekeys every 64 kB here: key exchanges this server did not start
    ref catArgv.append(["-o", "RekeyLimit=64K"]);
    ref catArgv.append(["{user}@127.0.0.1", "cat"]);
    let input = "line\n".repeat(200000);
    match process.start(catArgv, process.Options { stdin: .pipe, stdout: .pipe, stderr: .pipe }) {
        Ok(child) => {
            let out = child.output(input);
            check(ref r, out.isOk() && out.unwrap().stdout == input, "ssh -> server: 1 MB through cat, rekeyed by ssh");
        },
        Err(e) => check(ref r, false, "ssh -> server: cat"),
    }
    // ssh -W: direct-tcpip on stdin and stdout
    let echo = net.tcpListen("127.0.0.1:0")?;
    let echoTask = spawn echoServer(echo);
    var List<str> w = [sshBin];
    ref w.append(base);
    ref w.append(key);
    ref w.append(["-W", "127.0.0.1:{echo.port()}", "{user}@127.0.0.1"]);
    match process.start(w, process.Options { stdin: .pipe, stdout: .pipe, stderr: .pipe }) {
        Ok(child) => {
            let out = child.output("via ssh -W\n");
            check(ref r, out.isOk() && out.unwrap().stdout == "echo via ssh -W\n", "ssh -> server: ssh -W (direct-tcpip)");
        },
        Err(e) => check(ref r, false, "ssh -> server: ssh -W"),
    }
    echoTask.cancel();

    // OpenSSH's sftp against this server
    let upload = pattern(1500000);
    let ignored5 = fs.writeBytes("{dir}/up.bin", upload);
    let batch = "mkdir d\ncd d\nput {dir}/up.bin up.bin\nls -l\nget up.bin {dir}/down.bin\nrename up.bin moved.bin\nln -s moved.bin link\nls\nrm link\n";
    let ignored6 = fs.write("{dir}/batch", batch);
    var List<str> sargv = [sftpBin, "-b", "{dir}/batch", "-o", "StrictHostKeyChecking=yes", "-o", "UserKnownHostsFile={dir}/known_hosts", "-o", "LogLevel=ERROR", "-P", "{port}", "-i", "{dir}/user_ed25519", "-o", "IdentitiesOnly=yes", "{user}@127.0.0.1"];
    let so = process.run(sargv);
    let listing = so.isOk() ? so.unwrap().stdout : "";
    check(ref r, so.isOk() && so.unwrap().status.success(), "sftp -> server: batch ran");
    check(ref r, listing.contains("1500000") && listing.contains("up.bin"), "sftp -> server: ls -l shows the upload");
    check(ref r, same(fs.read("{dir}/down.bin").or(List<u8>()), upload), "sftp -> server: download matches the upload");
    check(ref r, same(fs.read("{root}/d/moved.bin").or(List<u8>()), upload) && !fs.exists("{root}/d/link"), "sftp -> server: rename, symlink and rm on disk");
    server.cancel();
}
