// upgrade: installing a release from the update feed (a port of
// install/upgrade.go). The releases list and the files come over HTTP(S)
// through std.net.http (HTTPS through std.net.tls, the system's OpenSSL),
// or from file:// URLs; packages are unpacked here (tar.gz through
// std.io.compression.gzip, zip with stored or deflated members).

import minstall.layout;
import minstall.files;
import minstall.osys;
import minstall.fpath;
import std.net.http;
import std.encoding.json;
import std.io.compression.gzip;
import std.io.compression.deflate;

// Where releases come from. BISMUTH_RELEASES_API and BISMUTH_DOWNLOAD
// override them (install.sh and install.ps1 read the same variables), for
// a mirror or a test: file:// URLs work, with the API's list a JSON file.
const DEFAULT_RELEASES_API = "https://git.philab.io/api/v1/repos/ryan/bismuth/releases";
const DEFAULT_DOWNLOAD = "https://git.philab.io/ryan/bismuth/releases/download";

// UpgradeOptions says which release to install and how.
struct UpgradeOptions {
    layout.Options opts;
    // want is the version to install ("0.1.30" or "v0.1.30"); "" is the
    // latest release.
    str want;
    // force installs want (or the latest) even when it isn't newer than
    // what is installed.
    bool force;
    // installArgs are passed to the downloaded bic's install command.
    List<str> installArgs;
    // api is the releases list (default BISMUTH_RELEASES_API or
    // DEFAULT_RELEASES_API); download is the base of the release files,
    // which are at download/<tag>/<file>.
    str api;
    str download;
    str goarch;
}

fn newUpgradeOptions(view layout.Options o) : UpgradeOptions {
    UpgradeOptions { opts: o, want: "", force: false, installArgs: List<str>(), api: "", download: "", goarch: "" }
}

// upgrade downloads a release package for this machine, checks it
// against the release's SHA256SUMS and runs the bic inside it with
// `install`, so the new version installs itself over the old one.
fn upgrade(ref UpgradeOptions u) : str {
    var err = layout.defaults(ref u.opts);
    if err != "" { return err; }
    if u.goarch == "" { u.goarch = osys.hostArch(); }
    if u.api == "" { u.api = firstNonEmpty(layout.getenv(u.opts, "BISMUTH_RELEASES_API"), DEFAULT_RELEASES_API); }
    if u.download == "" { u.download = firstNonEmpty(layout.getenv(u.opts, "BISMUTH_DOWNLOAD"), DEFAULT_DOWNLOAD); }
    let l = layout.resolve(ref u.opts, ref err);
    if err != "" { return err; }
    var have = u.opts.version;
    var ok = false;
    let m = files.readManifest(l, ref ok);
    if ok && m.version != "" { have = m.version; }
    var tag = "";
    if u.want != "" {
        tag = "v{trimV(u.want)}";
    } else {
        tag = latestTag(u.api, ref err);
        if err != "" { return err; }
    }
    let ver = trimV(tag);
    if !u.force {
        let c = compareVersions(ver, have);
        if c == 0 {
            layout.say(ref u.opts, "bic {have} is up to date\n");
            return "";
        }
        if c < 0 && u.want == "" {
            layout.say(ref u.opts, "bic {have} is newer than the latest release ({ver}); nothing to do\n");
            return "";
        }
        if c < 0 { return "{ver} is older than the installed {have}; use --force to install it anyway"; }
    }
    var ext = "";
    let plat = platform(u.opts.goos, u.goarch, ref ext, ref err);
    if err != "" { return err; }
    let pkg = "bic-{ver}-{plat}{ext}";
    let base = "{trimRightSlashes(u.download)}/{tag}/";
    let sums = fetchBytes("{base}SHA256SUMS", ref err);
    if err != "" { return err; }
    let want = sumFor(sums, pkg, ref err);
    if err != "" { return "{base}SHA256SUMS: {err}"; }
    var tmp = "";
    err = osys.mkdirTemp("", "bic-upgrade-", ref tmp);
    if err != "" { return err; }
    err = upgradeIn(ref u, l, tmp, ver, pkg, ext, base, want);
    osys.removeAll(tmp);
    err
}

// upgradeIn is the rest of upgrade, in the temporary directory tmp (which
// upgrade removes afterwards, as Go's defer does).
fn upgradeIn(ref UpgradeOptions u, view layout.Layout l, view str tmp, view str ver, view str pkg, view str ext, view str base, view str want) : str {
    layout.say(ref u.opts, "downloading {base}{pkg}\n");
    let archive = fpath.join(tmp, pkg);
    var err = "";
    let got = download("{base}{pkg}", archive, ref err);
    if err != "" { return err; }
    if got != want { return "{pkg}: SHA-256 is {got}, SHA256SUMS says {want}; not installing it"; }
    layout.say(ref u.opts, "checked {pkg} against SHA256SUMS\n");
    let dir = fpath.join(tmp, "x");
    if ext == ".zip" {
        err = unzip(archive, dir);
    } else {
        err = untar(archive, dir);
    }
    if err != "" { return "unpacking {pkg}: {err}"; }
    let bic = fpath.join3(dir, pkg.sub(0, pkg.len() - ext.len()), layout.exe(l, "bic"));
    if !osys.exists(bic) { return "{pkg} has no {layout.exe(l, "bic")}"; }
    var argv = List<str>();
    ref argv.push(bic);
    ref argv.push("install");
    for a in u.installArgs { ref argv.push(a); }
    var re = "";
    if u.opts.capture {
        var out = "";
        re = osys.runCombined(argv, ref out);
        layout.say(ref u.opts, out);
    } else {
        re = osys.runToStdout(argv);
    }
    if re != "" { return "bic {ver} install: {re}"; }
    ""
}

fn trimV(view str s) : str {
    if s.startsWith("v") { return s.sub(1, s.len()); }
    "{s}"
}

fn trimRightSlashes(view str s) : str {
    var e = s.len();
    while e > 0 && s.byteAt(e - 1) == 47 { e -= 1; }
    s.sub(0, e)
}

fn firstNonEmpty(view str a, view str b) : str {
    if a != "" { return "{a}"; }
    "{b}"
}

// platform names the release package for an OS and architecture: the
// part after bic-VERSION- (returned) and the archive's extension (ext).
fn platform(view str goos, view str goarch, ref str ext, ref str err) : str {
    let k = "{goos}/{goarch}";
    if k == "linux/amd64" {
        ext = ".tar.gz";
        return "linux-x86_64";
    }
    if k == "linux/arm64" {
        ext = ".tar.gz";
        return "linux-arm64";
    }
    if k == "windows/amd64" || k == "windows/arm64" {
        // Windows 11 on Arm runs x64 programs
        ext = ".zip";
        return "windows-x86_64";
    }
    if k == "darwin/amd64" {
        ext = ".tar.gz";
        return "macos-x86_64";
    }
    if k == "darwin/arm64" {
        ext = ".tar.gz";
        return "macos-arm64";
    }
    err = "no bic release for {goos}/{goarch}";
    ""
}

// compareVersions orders versions such as 0.1.23 and 0.0.0-ci.5: numeric
// parts compared as numbers, and a version with a -suffix before the same
// version without one. It returns -1, 0 or 1.
fn compareVersions(view str a0, view str b0) : int {
    let a = trimV(a0);
    let b = trimV(b0);
    var am = a;
    var apre = "";
    let ai = a.find("-");
    if ai != null {
        am = a.sub(0, ai);
        apre = a.sub(ai + 1, a.len());
    }
    var bm = b;
    var bpre = "";
    let bi = b.find("-");
    if bi != null {
        bm = b.sub(0, bi);
        bpre = b.sub(bi + 1, b.len());
    }
    let c = compareDotted(am, bm);
    if c != 0 { return c; }
    if apre == bpre { return 0; }
    if apre == "" { return 1; }
    if bpre == "" { return -1; }
    compareDotted(apre, bpre)
}

fn compareDotted(view str a, view str b) : int {
    let xs = a.split(".");
    let ys = b.split(".");
    var i = 0;
    while i < xs.len() || i < ys.len() {
        var x = "";
        var y = "";
        if i < xs.len() { x = xs[i]; }
        if i < ys.len() { y = ys[i]; }
        var xok = false;
        var yok = false;
        let xn = atoi(x, ref xok);
        let yn = atoi(y, ref yok);
        if xok && yok {
            if xn != yn {
                if xn < yn { return -1; }
                return 1;
            }
        } else if x != y {
            if x < y { return -1; }
            return 1;
        }
        i += 1;
    }
    0
}

// atoi is strconv.Atoi: an optional sign and decimal digits, in range.
fn atoi(view str s, ref bool ok) : int {
    ok = false;
    var i = 0;
    var neg = false;
    if s.len() > 0 && (s.byteAt(0) == 43 || s.byteAt(0) == 45) {
        neg = s.byteAt(0) == 45;
        i = 1;
    }
    if i >= s.len() { return 0; }
    var n = 0;
    while i < s.len() {
        let c = s.byteAt(i);
        if c < 48 || c > 57 { return 0; }
        let d = int(c) - 48;
        if n > (9223372036854775807 - d) / 10 {
            // out of range: Atoi returns the clamped value and an error
            return 0;
        }
        n = n * 10 + d;
        i += 1;
    }
    ok = true;
    neg ? -n : n
}

// latestTag returns the newest published release's tag from the releases
// list.
fn latestTag(view str api, ref str err) : str {
    let b = fetchBytes(api, ref err);
    if err != "" { return ""; }
    var best = "";
    match json.parse(b) {
        Ok(v) => {
            if v.isNull() {
                err = "{api} lists no releases";
                return "";
            }
            if !v.isArray() {
                err = "{api}: json: cannot unmarshal {jsonKind(v)} into Go value of type []struct \{ Tag string \"json:\\\"tag_name\\\"\"; Draft bool \"json:\\\"draft\\\"\"; Prerelease bool \"json:\\\"prerelease\\\"\" }";
                return "";
            }
            var tags = List<str>();
            var drafts = List<bool>();
            var pres = List<bool>();
            for r in v.items() {
                var tag = "";
                var draft = false;
                var pre = false;
                if !r.isObject() && !r.isNull() {
                    err = "{api}: json: cannot unmarshal {jsonKind(r)} into Go value of type struct \{ Tag string \"json:\\\"tag_name\\\"\"; Draft bool \"json:\\\"draft\\\"\"; Prerelease bool \"json:\\\"prerelease\\\"\" }";
                    return "";
                }
                for mb in r.members() {
                    let k = mb.key.toLower();
                    let x = mb.value;
                    if k == "tag_name" {
                        if x.isStr() {
                            tag = x.str() ?? "";
                        } else if !x.isNull() {
                            err = "{api}: json: cannot unmarshal {jsonKind(x)} into Go struct field .tag_name of type string";
                            return "";
                        }
                    } else if k == "draft" || k == "prerelease" {
                        var bv = false;
                        if x.isBool() {
                            bv = x.bool() ?? false;
                        } else if !x.isNull() {
                            err = "{api}: json: cannot unmarshal {jsonKind(x)} into Go struct field .{k} of type bool";
                            return "";
                        } else if k == "draft" {
                            bv = draft;
                        } else {
                            bv = pre;
                        }
                        if k == "draft" { draft = bv; } else { pre = bv; }
                    }
                }
                ref tags.push(tag);
                ref drafts.push(draft);
                ref pres.push(pre);
            }
            var i = 0;
            while i < tags.len() {
                let t = tags[i];
                if !drafts[i] && !pres[i] && t.startsWith("v") {
                    if best == "" || compareVersions(t, best) > 0 { best = t; }
                }
                i += 1;
            }
        },
        Err(e) => {
            err = "{api}: {e.message()}";
            return "";
        },
    }
    if best == "" {
        err = "{api} lists no releases";
        return "";
    }
    best
}

// jsonKind is how encoding/json names a JSON value's type in errors.
fn jsonKind(view json.Value v) : str {
    match v {
        Null => "null",
        Bool(b) => "bool",
        Int(i) => "number",
        Float(f) => "number",
        Str(s) => "string",
        Array(a) => "array",
        Object(o) => "object",
    }
}

// sumFor finds file's SHA-256 in a SHA256SUMS file.
fn sumFor(view str sums, view str file, ref str err) : str {
    for line in sums.split("\n") {
        let f = fields(line);
        if f.len() == 2 {
            var name = f[1];
            if name.startsWith("*") { name = name.sub(1, name.len()); }
            if name == file { return f[0].toLower(); }
        }
    }
    err = "no checksum for {file}";
    ""
}

// fields is strings.Fields for ASCII white space.
fn fields(view str s) : List<str> {
    var out = List<str>();
    var i = 0;
    let n = s.len();
    while i < n {
        while i < n && isSpace(s.byteAt(i)) { i += 1; }
        let start = i;
        while i < n && !isSpace(s.byteAt(i)) { i += 1; }
        if i > start { ref out.push(s.sub(start, i)); }
    }
    out
}

fn isSpace(u8 c) : bool { c == 32 || c == 9 || c == 10 || c == 13 || c == 11 || c == 12 }

// urlScheme is the scheme url.Parse finds: letters, digits, + - . after a
// letter, up to ":"; "" for none.
fn urlScheme(view str raw) : str {
    var i = 0;
    while i < raw.len() {
        let c = raw.byteAt(i);
        let letter = (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
        if letter {
            i += 1;
            continue;
        }
        if i > 0 && ((c >= 48 && c <= 57) || c == 43 || c == 45 || c == 46) {
            i += 1;
            continue;
        }
        if c == 58 && i > 0 { return raw.sub(0, i).toLower(); }
        return "";
    }
    ""
}

// filePath is the path of a file:// URL (url.Parse's Path, decoded).
fn filePath(view str raw) : str {
    var rest = raw.sub(5, raw.len());  // after "file:"
    if rest.startsWith("//") {
        rest = rest.sub(2, rest.len());
        var i = 0;
        while i < rest.len() && rest.byteAt(i) != 47 { i += 1; }
        rest = rest.sub(i, rest.len());
    }
    var e = rest.len();
    let q = rest.find("?");
    if q != null { e = q; }
    let h = rest.find("#");
    if h != null && h < e { e = h; }
    var p = percentDecode(rest.sub(0, e));
    if p.len() > 2 && p.byteAt(0) == 47 && p.byteAt(2) == 58 { p = p.sub(1, p.len()); }  // file:///C:/...
    fpath.fromSlash(p)
}

fn hexVal(u8 c) : int {
    if c >= 48 && c <= 57 { return int(c) - 48; }
    if c >= 97 && c <= 102 { return int(c) - 87; }
    if c >= 65 && c <= 70 { return int(c) - 55; }
    -1
}

fn percentDecode(view str s) : str {
    var b = StrBuf.new();
    var i = 0;
    while i < s.len() {
        let c = s.byteAt(i);
        if c == 37 && i + 2 < s.len() + 0 && hexVal(s.byteAt(i + 1)) >= 0 && hexVal(s.byteAt(i + 2)) >= 0 {
            ref b.writeByte(u8.wrap(hexVal(s.byteAt(i + 1)) * 16 + hexVal(s.byteAt(i + 2))));
            i += 3;
            continue;
        }
        ref b.writeByte(c);
        i += 1;
    }
    b.str()
}

// fetch reads an http(s) or file URL (Go's open and io.ReadAll).
fn fetch(view str raw, ref str err) : str {
    let scheme = urlScheme(raw);
    if scheme == "file" {
        return osys.readFile(filePath(raw), ref err);
    }
    if scheme != "http" && scheme != "https" {
        err = "Get \"{raw}\": unsupported protocol scheme \"{scheme}\"";
        return "";
    }
    var req = http.Request { url: "{raw}", timeout: 300.s };
    req.proxy = proxyFor(raw, scheme);
    match await http.send(req) {
        Ok(r) => {
            if r.status != 200 {
                err = "{raw}: {r.status} {r.reason}";
                return "";
            }
            r.body
        },
        Err(e) => {
            err = "Get \"{raw}\": {httpErrText(e)}";
            ""
        },
    }
}

fn httpErrText(view http.HttpError e) : str {
    match e {
        BadUrl(u) => "invalid URL {u}",
        Unsupported(w) => "unsupported: {w}",
        Connect(a) => "dial tcp {a}: cannot connect",
        Io => "connection lost",
        BadResponse => "malformed HTTP response",
        Timeout => "timeout (Client.Timeout exceeded)",
        Cancelled => "context canceled",
        TooManyRedirects(u) => "stopped after 10 redirects",
        Tls(m) => "tls: {m}",
        // TooLarge, and variants a newer std adds (stage 1 is built with
        // the released bic's std, which may not have them)
        _ => "response too large",
    }
}

// proxyFor is http.ProxyFromEnvironment: HTTPS_PROXY for https URLs,
// HTTP_PROXY for http ones, none for NO_PROXY hosts and loopback.
fn proxyFor(view str raw, view str scheme) : str {
    var proxy = "";
    if scheme == "https" {
        proxy = firstNonEmpty(osys.getenv("HTTPS_PROXY"), osys.getenv("https_proxy"));
    } else if osys.getenv("REQUEST_METHOD") == "" {
        proxy = firstNonEmpty(osys.getenv("HTTP_PROXY"), osys.getenv("http_proxy"));
    }
    if proxy == "" { return ""; }
    if urlScheme(proxy) == "" || proxy.find("://") == null { proxy = "http://{proxy}"; }
    // the request's host
    var host = raw.sub((raw.find("://") ?? 0) + 3, raw.len());
    var e = 0;
    while e < host.len() && host.byteAt(e) != 47 && host.byteAt(e) != 63 && host.byteAt(e) != 35 { e += 1; }
    host = host.sub(0, e);
    let at = host.rfind("@");
    if at != null { host = host.sub(at + 1, host.len()); }
    if host.startsWith("[") {
        let close = host.find("]");
        if close != null { host = host.sub(1, close); }
    } else {
        let colon = host.rfind(":");
        if colon != null { host = host.sub(0, colon); }
    }
    host = host.toLower();
    if host == "localhost" || host.startsWith("127.") || host == "::1" { return ""; }
    let noProxy = firstNonEmpty(osys.getenv("NO_PROXY"), osys.getenv("no_proxy"));
    for p0 in noProxy.split(",") {
        var p = p0.trim().toLower();
        if p == "" { continue; }
        if p == "*" { return ""; }
        let colon = p.rfind(":");
        if colon != null && !p.contains("]") { p = p.sub(0, colon); }
        if p.startsWith("*.") { p = p.sub(1, p.len()); }
        if p.startsWith(".") {
            if host.endsWith(p) || host == p.sub(1, p.len()) { return ""; }
        } else if host == p || host.endsWith(".{p}") {
            return "";
        }
    }
    proxy
}

// fetchBytes reads a URL, up to 16 MiB of it.
fn fetchBytes(view str raw, ref str err) : str {
    let b = fetch(raw, ref err);
    if err != "" { return ""; }
    if b.len() > 16777216 { return b.sub(0, 16777216); }
    b
}

// download saves a URL to path and returns its SHA-256.
fn download(view str raw, view str path, ref str err) : str {
    let b = fetch(raw, ref err);
    if err != "" { return ""; }
    let we = osys.writeFileTrunc(path, b, 438);
    if we != "" {
        err = we;
        return "";
    }
    files.sha256Hex(b)
}

// quote is strconv.Quote for the names in messages.
fn quote(view str s) : str {
    let digits = "0123456789abcdef";
    var b = StrBuf.new();
    ref b.writeByte(34);
    var i = 0;
    while i < s.len() {
        let c = s.byteAt(i);
        if c == 34 || c == 92 {
            ref b.writeByte(92);
            ref b.writeByte(c);
        } else if c == 10 {
            ref b.write("\\n");
        } else if c == 9 {
            ref b.write("\\t");
        } else if c == 13 {
            ref b.write("\\r");
        } else if c < 32 || c == 127 {
            ref b.write("\\x");
            ref b.writeByte(digits.byteAt(int(c) >> 4));
            ref b.writeByte(digits.byteAt(int(c) & 15));
        } else {
            ref b.writeByte(c);
        }
        i += 1;
    }
    ref b.writeByte(34);
    b.str()
}

// safeJoin joins an archive member's name to dir, refusing names that
// would land outside it.
fn safeJoin(view str dir, view str name0, ref str err) : str {
    let name = fpath.fromSlash(name0);
    if fpath.isAbs(name) || fpath.volumeName(name) != "" || name0.startsWith("/") || name0.startsWith("\\") {
        err = "archive member {quote(name)} is an absolute path";
        return "";
    }
    let p = fpath.join(dir, name);
    var re = "";
    let rel = fpath.rel(dir, p, ref re);
    if re != "" || rel == ".." || rel.startsWith("..{fpath.sepStr()}") {
        err = "archive member {quote(name)} is outside the archive";
        return "";
    }
    p
}

fn writeMember(view str p, view str data, int mode) : str {
    let me = osys.mkdirAll(fpath.dir(p), 493);
    if me != "" { return me; }
    osys.writeFileTrunc(p, data, mode)
}

fn toBytes(view str s) : List<u8> { s.bytes() }

fn fromBytes(view List<u8> b) : str unsafe { core.strFromBytes(b.asSlice().data(), b.len) }

// octal parses a tar numeric field: octal text, or base-256 when the
// first byte has its high bit set.
fn tarNumber(view str h, int off, int n, ref bool ok) : int {
    ok = true;
    let c0 = h.byteAt(off);
    if (c0 & 128) != 0 {
        var v = int(c0 & 127);
        if (c0 & 64) != 0 {
            ok = false;  // negative
            return 0;
        }
        var i = 1;
        while i < n {
            v = (v << 8) | int(h.byteAt(off + i));
            i += 1;
        }
        return v;
    }
    var i = 0;
    while i < n && (h.byteAt(off + i) == 32 || h.byteAt(off + i) == 0) { i += 1; }
    var e = n;
    while e > i && (h.byteAt(off + e - 1) == 32 || h.byteAt(off + e - 1) == 0) { e -= 1; }
    var v = 0;
    while i < e {
        let c = h.byteAt(off + i);
        if c < 48 || c > 55 {
            ok = false;
            return 0;
        }
        v = v * 8 + int(c) - 48;
        i += 1;
    }
    v
}

// cString is a NUL-terminated header field.
fn cString(view str h, int off, int n) : str {
    var e = 0;
    while e < n && h.byteAt(off + e) != 0 { e += 1; }
    h.sub(off, off + e)
}

// paxPath finds the path record of a PAX extended header.
fn paxPath(view str data, ref bool found) : str {
    found = false;
    var path = "";
    var i = 0;
    while i < data.len() {
        var j = i;
        while j < data.len() && data.byteAt(j) != 32 { j += 1; }
        var ok = false;
        let n = atoi(data.sub(i, j), ref ok);
        if !ok || n <= 0 || i + n > data.len() { break; }
        let rec = data.sub(j + 1, i + n - 1);  // without the newline
        let eq = rec.find("=");
        if eq != null && rec.sub(0, eq) == "path" {
            path = rec.sub(eq + 1, rec.len());
            found = true;
        }
        i += n;
    }
    path
}

// untar unpacks a .tar.gz into dir: directories and regular files.
fn untar(view str archive, view str dir) : str {
    var err = "";
    let gz = osys.readFile(archive, ref err);
    if err != "" { return err; }
    var data = "";
    match gzip.decompress(toBytes(gz)) {
        Ok(b) => { data = fromBytes(b); },
        Err(e) => match e {
            TooShort => { return "unexpected EOF"; },
            BadData => { return "gzip: invalid header"; },
        },
    }
    var pos = 0;
    var longName = "";
    var hasLong = false;
    loop {
        if pos + 512 > data.len() {
            if pos == data.len() { return ""; }
            return "unexpected EOF";
        }
        let h = data.sub(pos, pos + 512);
        pos += 512;
        var zero = true;
        var k = 0;
        while k < 512 {
            if h.byteAt(k) != 0 {
                zero = false;
                break;
            }
            k += 1;
        }
        if zero { return ""; }
        // the checksum: unsigned (or signed) sum with the field as spaces
        var ok = false;
        let want = tarNumber(h, 148, 8, ref ok);
        var us = 0;
        var ss = 0;
        k = 0;
        while k < 512 {
            var c = int(h.byteAt(k));
            if k >= 148 && k < 156 { c = 32; }
            us += c;
            ss += c >= 128 ? c - 256 : c;
            k += 1;
        }
        if !ok || (want != us && want != ss) { return "archive/tar: invalid header"; }
        let size = tarNumber(h, 124, 12, ref ok);
        if !ok || size < 0 { return "archive/tar: invalid header"; }
        let mode = tarNumber(h, 100, 8, ref ok);
        var flag = h.byteAt(156);
        var name = cString(h, 0, 100);
        if h.sub(257, 262) == "ustar" && h.byteAt(262) == 0 {
            let prefix = cString(h, 345, 155);
            if prefix != "" { name = "{prefix}/{name}"; }
        }
        let padded = (size + 511) / 512 * 512;
        if pos + size > data.len() { return "unexpected EOF"; }
        let body = data.sub(pos, pos + size);
        pos += padded;
        if pos > data.len() { pos = data.len(); }
        if flag == 76 {  // 'L': GNU long name of the next member
            longName = cString(body, 0, body.len());
            hasLong = true;
            continue;
        }
        if flag == 120 {  // 'x': PAX extended header of the next member
            var found = false;
            let p = paxPath(body, ref found);
            if found {
                longName = p;
                hasLong = true;
            }
            continue;
        }
        if flag == 75 || flag == 103 { continue; }  // 'K' long link name, 'g' global header
        if hasLong {
            name = longName;
            hasLong = false;
        }
        if flag == 0 {
            flag = name.endsWith("/") ? 53 : 48;
        }
        let p = safeJoin(dir, name, ref err);
        if err != "" { return err; }
        if flag == 53 {  // '5': a directory
            let me = osys.mkdirAll(p, 493);
            if me != "" { return me; }
        } else if flag == 48 {  // '0': a regular file
            let we = writeMember(p, body, (mode & 511) | 384);
            if we != "" { return we; }
        }
    }
}

fn le16(view str b, int off) : int { int(b.byteAt(off)) | (int(b.byteAt(off + 1)) << 8) }

fn le32(view str b, int off) : int { le16(b, off) | (le16(b, off + 2) << 16) }

// unzip unpacks a .zip into dir: stored and deflated members.
fn unzip(view str archive, view str dir) : str {
    var err = "";
    let z = osys.readFile(archive, ref err);
    if err != "" { return "open {archive}: {err}"; }
    // the end of central directory record, in the last 64 KiB
    var eocd = -1;
    var i = z.len() - 22;
    let stop = z.len() - 22 - 65535;
    while i >= 0 && i >= stop {
        if le32(z, i) == 101010256 {
            eocd = i;
            break;
        }
        i -= 1;
    }
    if eocd < 0 { return "zip: not a valid zip file"; }
    let count = le16(z, eocd + 10);
    var off = le32(z, eocd + 16);
    if count == 65535 || off == 4294967295 { return "zip: not a valid zip file"; }
    var k = 0;
    while k < count {
        if off + 46 > z.len() || le32(z, off) != 33639248 { return "zip: not a valid zip file"; }
        let creator = le16(z, off + 4) >> 8;
        let method = le16(z, off + 10);
        let crc = le32(z, off + 16);
        let csize = le32(z, off + 20);
        let usize = le32(z, off + 24);
        let nlen = le16(z, off + 28);
        let xlen = le16(z, off + 30);
        let clen = le16(z, off + 32);
        let attrs = le32(z, off + 38);
        let local = le32(z, off + 42);
        let name = z.sub(off + 46, off + 46 + nlen);
        off += 46 + nlen + xlen + clen;
        k += 1;
        let p = safeJoin(dir, name, ref err);
        if err != "" { return err; }
        var isDir = name.endsWith("/");
        if creator == 3 || creator == 19 {
            isDir = isDir || ((attrs >> 16) & 61440) == 16384;
        } else if creator == 0 || creator == 11 {
            isDir = isDir || (attrs & 16) != 0;
        }
        if isDir {
            let me = osys.mkdirAll(p, 493);
            if me != "" { return me; }
            continue;
        }
        if local + 30 > z.len() || le32(z, local) != 67324752 { return "zip: not a valid zip file"; }
        let start = local + 30 + le16(z, local + 26) + le16(z, local + 28);
        if start + csize > z.len() { return "unexpected EOF"; }
        let raw = z.sub(start, start + csize);
        var body = "";
        if method == 0 {
            body = raw;
        } else if method == 8 {
            match deflate.decompress(toBytes(raw), deflate.Format.Raw) {
                Ok(b) => { body = fromBytes(b); },
                Err(e) => { return "flate: corrupt input"; },
            }
        } else {
            return "zip: unsupported compression algorithm";
        }
        if body.len() != usize || int(deflate.crc32(toBytes(body))) != crc { return "zip: checksum error"; }
        let we = writeMember(p, body, 493);
        if we != "" { return we; }
    }
    ""
}
