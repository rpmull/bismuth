// known_hosts and authorized_keys, as OpenSSH reads them (sshd(8)'s
// "SSH_KNOWN_HOSTS FILE FORMAT" and "AUTHORIZED_KEYS FILE FORMAT"): host
// patterns with * and ?, negation with !, [host]:port for ports other
// than 22, hashed names (|1|salt|HMAC-SHA1), and the @revoked marker.

import std.crypto;
import std.encoding.base64;
import std.io.fs;

// HostStatus is what known_hosts says about a host's key.
enum HostStatus {
    Known,
    Unknown,              // no key of this type is listed for the host
    Changed(int line),    // another key of this type is listed, at line
    Revoked(int line),    // the key is marked @revoked
}

// KnownHost is one known_hosts line.
struct KnownHost {
    str marker;           // "", "@revoked" or "@cert-authority"
    str hosts;            // the comma-separated patterns, or one hashed name
    PublicKey key;
    str comment;
    int line;             // 1-based
}

// KnownHosts is a parsed known_hosts file.
struct KnownHosts {
    List<KnownHost> entries = [];

    // check looks the host's key up: port 22 is the plain name, others
    // "[host]:port".
    fn check(view self, view str host, int port, view PublicKey key) : HostStatus {
        let name = hostName(host, port);
        var changed = 0;
        var found = false;
        for e in self.entries {
            if e.marker == "@cert-authority" || !hostMatches(e.hosts, name) { continue; }
            if e.marker == "@revoked" {
                if e.key.equals(key) { return HostStatus.Revoked(e.line); }
                continue;
            }
            if e.key.equals(key) {
                found = true;
            } else if e.key.algorithm() == key.algorithm() && changed == 0 {
                changed = e.line;
            }
        }
        if found { return HostStatus.Known; }
        if changed != 0 { return HostStatus.Changed(changed); }
        HostStatus.Unknown
    }

    // keysFor lists the keys known for a host.
    fn keysFor(view self, view str host, int port) : List<PublicKey> {
        let name = hostName(host, port);
        var out = List<PublicKey>();
        for e in self.entries {
            if e.marker.isEmpty() && hostMatches(e.hosts, name) { ref out.push(e.key); }
        }
        out
    }
}

// parseKnownHosts reads known_hosts text; lines that do not parse are
// skipped, as ssh skips them.
fn parseKnownHosts(view str text) : KnownHosts {
    var out = KnownHosts {};
    var n = 0;
    for raw in text.split("\n") {
        n += 1;
        let line = raw.trim();
        if line.isEmpty() || line.startsWith("#") { continue; }
        var f = splitFields(line);
        var marker = "";
        if f.len() > 0 && f[0].startsWith("@") {
            marker = f[0];
            ref f.remove(0);
        }
        if f.len() < 3 { continue; }
        let key = match PublicKey.parse("{f[1]} {f[2]}") {
            Ok(k) => k,
            Err(e) => { continue; },
        };
        var comment = "";
        if f.len() > 3 { comment = f.asSlice().sub(3, f.len()).join(" "); }
        ref out.entries.push(KnownHost { marker: marker, hosts: f[0], key: key, comment: comment, line: n });
    }
    out
}

// loadKnownHosts reads a known_hosts file; a missing one is empty.
fn loadKnownHosts(view str path) : KnownHosts {
    match fs.readText(path) {
        Ok(t) => parseKnownHosts(t),
        Err(e) => KnownHosts {},
    }
}

// defaultKnownHostsPath is ~/.ssh/known_hosts.
fn defaultKnownHostsPath() : str { "{homeDir()}/.ssh/known_hosts" }

// checkKnownHosts is Config's default host key check: the key must be
// listed for the host in ~/.ssh/known_hosts.
fn checkKnownHosts(str host, int port, PublicKey key) : bool {
    match loadKnownHosts(defaultKnownHostsPath()).check(host, port, key) {
        Known => true,
        _ => false,
    }
}

// acceptAnyHostKey trusts every host key: for tests and tunnels whose
// other end is known some other way, never for reaching a host by name.
fn acceptAnyHostKey(str host, int port, PublicKey key) : bool { true }

// hostName is how known_hosts names host:port.
fn hostName(view str host, int port) : str { port == 22 ? host.toLower() : "[{host.toLower()}]:{port}" }

// knownHostsLine is a line to add for host:port, with the name hashed
// when hashed is set (as HashKnownHosts does).
fn knownHostsLine(view str host, int port, view PublicKey key, bool hashed = false) : str {
    let name = hostName(host, port);
    if !hashed { return "{name} {key.text()}"; }
    let salt = crypto.randomBytes(20).or(crypto.sha1(name.bytes()));
    let mac = crypto.hmac(crypto.Hash.Sha1, salt, name.bytes());
    "|1|{base64.encode(salt)}|{base64.encode(mac)} {key.text()}"
}

// learnKnownHost appends host:port's key to a known_hosts file, making
// the file (and its directory) when needed.
fn learnKnownHost(view str path, view str host, int port, view PublicKey key, bool hashed = false) : void ! SshError {
    let slash = path.rfind("/");
    if slash != null && slash > 0 {
        let dir = path.sub(0, slash);
        if !fs.exists(dir) { let ignored = fs.makeDir(dir); }
    }
    var text = knownHostsLine(host, port, key, hashed).concat("\n");
    match fs.readText(path) {
        Ok(old) => { if !old.isEmpty() && !old.endsWith("\n") { text = "\n".concat(text); } },
        Err(e) => {},
    }
    match fs.append(path, text) {
        Ok(v) => {},
        Err(e) => { return SshError.Key("cannot write {path}"); },
    }
}

// hostMatches reports whether a known_hosts host field names name.
fn hostMatches(view str field, view str name) : bool {
    if field.startsWith("|1|") {
        let parts = field.split("|");
        if parts.len() != 4 { return false; }
        let salt = base64.decode(parts[2]);
        let want = base64.decode(parts[3]);
        if salt.isErr() || want.isErr() { return false; }
        let mac = crypto.hmac(crypto.Hash.Sha1, salt.unwrap(), name.bytes());
        return crypto.constantTimeEqual(mac, want.unwrap());
    }
    var hit = false;
    for p in field.split(",") {
        if p.startsWith("!") {
            if globMatch(p.sub(1, p.len()).toLower(), name) { return false; }
        } else if globMatch(p.toLower(), name) {
            hit = true;
        }
    }
    hit
}

// globMatch matches a pattern with * (any run) and ? (any one byte).
fn globMatch(view str pat, view str s) : bool {
    var pi = 0;
    var si = 0;
    var star = -1;
    var mark = 0;
    while si < s.len() {
        if pi < pat.len() && (pat.byteAt(pi) == 63 || pat.byteAt(pi) == s.byteAt(si)) {
            pi += 1;
            si += 1;
        } else if pi < pat.len() && pat.byteAt(pi) == 42 {
            star = pi;
            mark = si;
            pi += 1;
        } else if star >= 0 {
            pi = star + 1;
            mark += 1;
            si = mark;
        } else {
            return false;
        }
    }
    while pi < pat.len() && pat.byteAt(pi) == 42 { pi += 1; }
    pi == pat.len()
}

// AuthorizedKey is one authorized_keys line.
struct AuthorizedKey {
    str options;          // e.g. "no-pty,from=\"10.0.0.0/8\"", or ""
    PublicKey key;
    str comment;
}

// parseAuthorizedKeys reads authorized_keys text, skipping lines that do
// not parse.
fn parseAuthorizedKeys(view str text) : List<AuthorizedKey> {
    var out = List<AuthorizedKey>();
    for raw in text.split("\n") {
        let line = raw.trim();
        if line.isEmpty() || line.startsWith("#") { continue; }
        // a line either starts with the key type or with options (which
        // may hold quoted spaces)
        var opts = "";
        var rest = line;
        if !looksLikeKeyType(line) {
            var i = 0;
            var quoted = false;
            while i < line.len() {
                let b = line.byteAt(i);
                if b == 34 { quoted = !quoted; }
                if !quoted && (b == 32 || b == 9) { break; }
                i += 1;
            }
            opts = line.sub(0, i);
            rest = line.sub(i, line.len()).trim();
        }
        let f = splitFields(rest);
        if f.len() < 2 { continue; }
        let key = match PublicKey.parse("{f[0]} {f[1]}") {
            Ok(k) => k,
            Err(e) => { continue; },
        };
        var comment = "";
        if f.len() > 2 { comment = f.asSlice().sub(2, f.len()).join(" "); }
        ref out.push(AuthorizedKey { options: opts, key: key, comment: comment });
    }
    out
}

fn looksLikeKeyType(view str line) : bool {
    line.startsWith("ssh-") || line.startsWith("ecdsa-sha2-") || line.startsWith("sk-") || line.startsWith("rsa-sha2-")
}

// isAuthorized reports whether key is among keys.
fn isAuthorized(view List<AuthorizedKey> keys, view PublicKey key) : bool {
    for k in keys { if k.key.equals(key) { return true; } }
    false
}
