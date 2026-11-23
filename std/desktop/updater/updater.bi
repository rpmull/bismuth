// updater: an app updating itself from Tauri's updater manifests, as
// tauri-plugin-updater does: check the endpoints for a newer release,
// download this platform's build, verify its minisign signature against
// the app's release key, install it, and restart.
//
//     let cfg = updater.Config {
//         endpoints: ["https://releases.example.com/demo/latest.json"],
//         pubkey: RELEASE_KEY,               // Tauri's pubkey: the base64 of the .pub file (or the file)
//         currentVersion: "1.4.0",
//     };
//     let u = await updater.check(cfg)?;    // null: up to date
//     if u != null {
//         let bytes = await u.download((got, total) => print("{got}/{total}"))?;   // verified
//         u.install(bytes)?;                 // Windows: starts the installer and exits
//         updater.restart()?;                // Linux and macOS: the new build, same arguments
//     }
//
// Manifests. A static file (latest.json) names each platform's build:
//
//     {"version": "1.5.0", "notes": "...", "pub_date": "2026-11-01T12:00:00Z",
//      "platforms": {"linux-x86_64": {"signature": "...", "url": "https://.../demo.AppImage"},
//                    "windows-x86_64": {...}, "darwin-aarch64": {...}}}
//
// The key tried first is <os>-<arch>-<installer> (linux-x86_64-appimage,
// windows-x86_64-nsis or -msi, darwin-aarch64-app), then <os>-<arch>, or
// only Config.target when set; os is linux, windows or darwin and arch
// x86_64 or aarch64. A dynamic server answers with one platform's object
// ({"version", "notes", "pub_date", "url", "signature"}), or 204 when
// there is no update. In an endpoint, {{current_version}}, {{target}}
// (Config.target, else the os), {{arch}} and {{bundle_type}} (the
// installer) are replaced. Endpoints are tried in order until one
// answers 2xx or 204. A version may start with "v"; versions compare as
// SemVer 2.0 (pre-releases before their release, build metadata
// ignored), and missing minor or patch numbers count as 0.
//
// The signature is minisign's over the downloaded file (Tauri's
// `signature`, the base64 of the .sig file; std.crypto.minisign reads
// either form). download() verifies before it returns, and install()
// verifies again before anything is written, so a build that does not
// verify is never installed.
//
// Installing, per OS:
// - Linux: the AppImage the app runs from ($APPIMAGE) is replaced: the new
//   one is written beside it, made executable (0755) and renamed over it.
//   A .tar.gz holding an .AppImage (Tauri v1's format) is unpacked first.
//   Installs from .deb or .rpm are the package manager's: Unsupported.
// - macOS: the .app.tar.gz is unpacked beside the running .app (modes and
//   symbolic links kept, links must stay inside the bundle), the old
//   bundle is renamed aside, the new one moved into its place and the old
//   one removed. A bundle the user cannot write (one in /Applications
//   owned by another account) is an Install error: there is no
//   administrator prompt.
// - Windows: the NSIS .exe or the .msi (or a .zip holding one, Tauri v1's
//   format) is written to a folder in %TEMP% and started with
//   ShellExecuteW, with Tauri's arguments (Config.installMode: passive by
//   default: NSIS "/P /UPDATE /R /ARGS ...", msiexec "/i file /passive
//   /promptrestart AUTOLAUNCHAPP=True LAUNCHAPPARGS=..."), then
//   Config.beforeExit runs and the process exits: the installer replaces
//   the app and starts it again.

import std.crypto.minisign;
import std.io.archive;
import std.io.archive.tar;
import std.io.archive.zip;
import std.io.compression.gzip;
import std.io.fs;
import std.encoding.json;
import std.net.http;
import std.os;
import std.os.process;
import std.desktop;

enum UpdateError {
    Http(str why),          // no endpoint could be reached, or a download failed
    Status(int code, str url),
    Manifest(str why),      // the release JSON is not one
    Version(str text),      // a version that is not SemVer
    NoPlatform(List<str> targets),  // the release has no build for these keys
    Signature(str why),     // the build does not verify against the key
    Install(str why),
    Unsupported(str why),   // this app can't update itself this way (a .deb install, no .app bundle)
}

// InstallMode is how a Windows installer runs (Tauri's
// windows.installMode).
enum InstallMode {
    Passive,    // a progress bar, no questions (the default)
    Quiet,      // nothing shown (needs the rights to install already)
    BasicUi,    // the installer's own pages
}

struct Config {
    List<str> endpoints;
    str pubkey;                 // the release key: minisign's .pub file, its base64 (Tauri's), or its key line
    str currentVersion;
    str target = "";            // the platforms key; "": <os>-<arch>-<installer>, then <os>-<arch>
    str installer = "";         // "": appimage on Linux, nsis on Windows, app on macOS
    List<(str, str)> headers = [];  // sent with the check and the download
    Duration timeout = 30.s;    // each wait for a server
    int maxBytes = 1073741824;  // a larger build is refused
    InstallMode installMode = .Passive;
    fn() beforeExit = nothing;  // Windows: run after the installer starts, before the process exits
}

fn nothing() {}
fn noProgress(int got, int total) {}

// Asset is one platform's build in a release.
struct Asset {
    str url;
    str signature;
}

// Release is a manifest as read: its version and either its platforms
// (static) or one asset (dynamic).
struct Release {
    str version;
    str notes = "";
    str date = "";              // pub_date, RFC 3339 as written
    Map<str, Asset> platforms = Map<str, Asset>();
    Asset? asset = null;        // a dynamic server's answer
}

// Update is a newer release for this platform.
struct Update {
    str version;
    str currentVersion;
    str notes;
    str date;
    str target;                 // the platforms key it came from ("" for a dynamic answer)
    str url;
    str signature;
    priv Config config;

    // download fetches the build, reporting (bytes so far, total or -1)
    // as it arrives, and verifies its signature; the bytes returned are
    // verified.
    async fn download(view self, fn(int, int) progress = noProgress) : List<u8> ! UpdateError {
        let hs = headersOf(self.config, "application/octet-stream");
        let resp = match await http.open({ url: self.url, headers: hs, timeout: self.config.timeout }) {
            Ok(r) => r,
            Err(e) => { return UpdateError.Http("{self.url}: {e}"); },
        };
        if resp.status < 200 || resp.status > 299 {
            resp.reader().close();
            return UpdateError.Status(resp.status, self.url);
        }
        let r = resp.reader();
        let total = r.contentLength();
        if total > self.config.maxBytes {
            r.close();
            return UpdateError.Http("{self.url}: {total} bytes is more than the {self.config.maxBytes} allowed");
        }
        var buf = List<u8>.withCapacity(total > 0 ? total : 1048576);
        loop {
            let n = match await r.read(ref buf, 262144) {
                Ok(n) => n,
                Err(e) => { return UpdateError.Http("{self.url}: {e}"); },
            };
            if n == 0 { break; }
            if buf.len() > self.config.maxBytes {
                r.close();
                return UpdateError.Http("{self.url}: more than the {self.config.maxBytes} bytes allowed");
            }
            progress(buf.len(), total);
        }
        self.verify(buf)?;
        buf
    }

    // verify checks bytes against the release's signature and the key.
    fn verify(view self, view List<u8> bytes) : void ! UpdateError { verifyBytes(self.config.pubkey, bytes, self.signature) }

    // install verifies bytes and installs them (see the module's notes).
    // On Windows it does not return: the installer takes over.
    fn install(view self, view List<u8> bytes) : void ! UpdateError {
        self.verify(bytes)?;
        sysInstall(self, bytes)
    }

    // downloadAndInstall is download, then install.
    async fn downloadAndInstall(view self, fn(int, int) progress = noProgress) : void ! UpdateError {
        let bytes = await self.download(progress)?;
        self.install(bytes)
    }

    priv fn installMode(view self) : InstallMode { self.config.installMode }
    priv fn beforeExit(view self) { let f = self.config.beforeExit; f(); }
}

// check asks the endpoints for a release newer than c.currentVersion.
async fn check(Config c) : Update? ! UpdateError {
    let current = parseVersion(c.currentVersion)?;
    if c.endpoints.isEmpty() { return UpdateError.Http("no endpoints"); }
    var UpdateError? failed = null;
    for e in c.endpoints {
        let url = endpointUrl(e, c);
        let resp = match await http.send({ url: url, headers: headersOf(c, "application/json"), timeout: c.timeout, maxResponseBytes: 16777216 }) {
            Ok(r) => r,
            Err(err) => {
                failed = failed ?? UpdateError.Http("{url}: {err}");
                continue;
            },
        };
        if resp.status == 204 { return null; }
        if resp.status < 200 || resp.status > 299 {
            failed = failed ?? UpdateError.Status(resp.status, url);
            continue;
        }
        let rel = parseRelease(resp.body)?;
        let v = parseVersion(rel.version)?;
        if v <= current { return null; }
        let keys = targets(c);
        let (key, a) = pick(rel, keys)?;
        return Update {
            version: rel.version.startsWith("v") ? rel.version.sub(1, rel.version.len()) : rel.version,
            currentVersion: c.currentVersion,
            notes: rel.notes,
            date: rel.date,
            target: key,
            url: a.url,
            signature: a.signature,
            config: c,
        };
    }
    failed ?? UpdateError.Http("no endpoint answered")
}

fn headersOf(view Config c, str accept) : http.Headers {
    var hs = http.Headers.new();
    for h in c.headers { ref hs.set(h.0, h.1); }
    if !hs.has("Accept") { ref hs.set("Accept", accept); }
    hs
}

// ---------------------------------------------------------------- manifests (pure; tested)

// installerOf is c.installer, or this OS's usual one.
fn installerOf(view Config c) : str {
    if !c.installer.isEmpty() { return c.installer; }
    match desktop.tauriOs() {
        "windows" => "nsis",
        "darwin" => "app",
        _ => "appimage",
    }
}

// targets are the platforms keys tried, in order.
fn targets(view Config c) : List<str> {
    if !c.target.isEmpty() { return [c.target]; }
    let base = "{desktop.tauriOs()}-{desktop.tauriArch()}";
    [ "{base}-{installerOf(c)}", base ]
}

// endpointUrl is an endpoint with its {{...}} variables replaced.
fn endpointUrl(view str template, view Config c) : str {
    let target = c.target.isEmpty() ? desktop.tauriOs() : c.target;
    template.replace("\{\{current_version\}\}", urlEncode(c.currentVersion))
        .replace("\{\{target\}\}", target)
        .replace("\{\{arch\}\}", desktop.tauriArch())
        .replace("\{\{bundle_type\}\}", installerOf(c))
}

// urlEncode percent-encodes all but RFC 3986's unreserved characters
// (so '+' in build metadata is %2B).
fn urlEncode(view str s) : str {
    var b = StrBuf.withCapacity(s.len());
    for i in 0..s.len() {
        let c = s.byteAt(i);
        let plain = (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c == 45 || c == 46 || c == 95 || c == 126;
        if plain { ref b.writeByte(c); } else { ref b.write("%{int(c):02X}"); }
    }
    ref b.take()
}

// parseRelease reads a manifest: static (platforms) or dynamic (url and
// signature at the top).
fn parseRelease(view str text) : Release ! UpdateError {
    let doc = match json.parse(text) {
        Ok(v) => v,
        Err(e) => { return UpdateError.Manifest(e.message()); },
    };
    if !doc.isObject() { return UpdateError.Manifest("not a JSON object"); }
    let version = doc.get("version")?.str();
    if version == null { return UpdateError.Manifest("no version"); }
    var r = Release { version: version, notes: doc.get("notes")?.str() ?? "", date: doc.get("pub_date")?.str() ?? "" };
    let ps = doc.get("platforms");
    if ps != null && ps.isObject() {
        for m in ps.members() {
            let url = m.value.get("url")?.str();
            let sig = m.value.get("signature")?.str();
            if url == null || sig == null { return UpdateError.Manifest("platform {m.key}: no url or signature"); }
            ref r.platforms.set(m.key, Asset { url: url, signature: sig });
        }
        return r;
    }
    let url = doc.get("url")?.str();
    let sig = doc.get("signature")?.str();
    if url == null || sig == null { return UpdateError.Manifest("neither platforms nor url and signature"); }
    r.asset = Asset { url: url, signature: sig };
    r
}

// pick is the build for the first of keys the release has (a dynamic
// answer's one build, whatever the keys).
fn pick(view Release r, view List<str> keys) : (str, Asset) ! UpdateError {
    let one = r.asset;
    if one != null { return ("", one); }
    for k in keys {
        let a = r.platforms.get(k);
        if a != null { return (k, a); }
    }
    UpdateError.NoPlatform(keys.clone())
}

// verifyBytes checks a minisign signature (either form) over bytes with
// a public key (either form).
fn verifyBytes(view str pubkey, view List<u8> bytes, view str signature) : void ! UpdateError {
    let key = match minisign.PublicKey.parse(pubkey) {
        Ok(k) => k,
        Err(e) => { return UpdateError.Signature("the public key: {e.message()}"); },
    };
    let sig = match minisign.Signature.parse(signature) {
        Ok(s) => s,
        Err(e) => { return UpdateError.Signature("the signature: {e.message()}"); },
    };
    match key.verify(bytes, sig) {
        Ok => {},
        Err(e) => { return UpdateError.Signature(e.message()); },
    }
}

// ---------------------------------------------------------------- versions

// Version is a SemVer 2.0 version; < and > follow its precedence (build
// metadata is kept but not compared).
struct Version {
    int major;
    int minor;
    int patch;
    List<str> pre = [];
    str build = "";

    fn opCmp(view self, view Version o) : int {
        if self.major != o.major { return self.major < o.major ? -1 : 1; }
        if self.minor != o.minor { return self.minor < o.minor ? -1 : 1; }
        if self.patch != o.patch { return self.patch < o.patch ? -1 : 1; }
        // a pre-release comes before its release
        if self.pre.isEmpty() || o.pre.isEmpty() {
            if self.pre.isEmpty() && o.pre.isEmpty() { return 0; }
            return self.pre.isEmpty() ? 1 : -1;
        }
        let n = min(self.pre.len(), o.pre.len());
        for i in 0..n {
            let c = cmpIdent(self.pre[i], o.pre[i]);
            if c != 0 { return c; }
        }
        self.pre.len() == o.pre.len() ? 0 : (self.pre.len() < o.pre.len() ? -1 : 1)
    }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.write("{self.major}.{self.minor}.{self.patch}");
        if !self.pre.isEmpty() { ref b.write("-{self.pre.join(".")}"); }
        if !self.build.isEmpty() { ref b.write("+{self.build}"); }
    }
}

// cmpIdent orders pre-release identifiers: numbers numerically and
// before words, words by their bytes.
fn cmpIdent(view str a, view str b) : int {
    let na = isNumber(a);
    let nb = isNumber(b);
    if na && nb {
        // no leading zeros (parseVersion refuses them), so longer is larger
        if a.len() != b.len() { return a.len() < b.len() ? -1 : 1; }
        return a == b ? 0 : (a < b ? -1 : 1);
    }
    if na != nb { return na ? -1 : 1; }
    a == b ? 0 : (a < b ? -1 : 1)
}

fn isNumber(view str s) : bool {
    if s.isEmpty() { return false; }
    for i in 0..s.len() {
        let c = s.byteAt(i);
        if c < 48 || c > 57 { return false; }
    }
    true
}

// parseVersion reads "1.2.3", "v1.2.3-beta.2+build.5" or "1.2" (minor
// and patch default to 0).
fn parseVersion(view str text) : Version ! UpdateError {
    var s = text.trim();
    if s.startsWith("v") || s.startsWith("V") { s = s.sub(1, s.len()); }
    var build = "";
    let plus = s.find("+");
    if plus != null {
        build = s.sub(plus + 1, s.len());
        s = s.sub(0, plus);
        if build.isEmpty() { return UpdateError.Version(text); }
    }
    var List<str> pre = [];
    let dash = s.find("-");
    if dash != null {
        let p = s.sub(dash + 1, s.len());
        s = s.sub(0, dash);
        for id in p.split(".") {
            if id.isEmpty() { return UpdateError.Version(text); }
            for i in 0..id.len() {
                let c = id.byteAt(i);
                let ok = (c >= 48 && c <= 57) || (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c == 45;
                if !ok { return UpdateError.Version(text); }
            }
            if isNumber(id) && id.len() > 1 && id.byteAt(0) == 48 { return UpdateError.Version(text); }
            ref pre.push(id);
        }
    }
    let parts = s.split(".");
    if parts.len() < 1 || parts.len() > 3 { return UpdateError.Version(text); }
    var List<int> nums = [0, 0, 0];
    for i, p in parts {
        if !isNumber(p) || p.len() > 18 || (p.len() > 1 && p.byteAt(0) == 48) { return UpdateError.Version(text); }
        nums[i] = p.parseInt().or(0);
    }
    Version { major: nums[0], minor: nums[1], patch: nums[2], pre: pre, build: build }
}

// compareVersions is -1, 0 or 1 as a is older than, as new as, or newer
// than b.
fn compareVersions(view str a, view str b) : int ! UpdateError {
    let x = parseVersion(a)?;
    let y = parseVersion(b)?;
    x.opCmp(y)
}

// ---------------------------------------------------------------- restart

// restart starts this program again with the arguments it was given
// ($APPIMAGE inside an AppImage, so the new image runs) and exits.
fn restart() : void ! UpdateError {
    let image = os.env("APPIMAGE") ?? "";
    let exe = !image.isEmpty() && desktop.tauriOs() == "linux" ? image : os.exePath().or("");
    if exe.isEmpty() { return UpdateError.Install("cannot find this program's executable"); }
    let args = os.args();
    var argv = List<str>();
    ref argv.push(exe);
    for i in 1..args.len() { ref argv.push(args[i]); }
    match process.start(argv, { newSession: true }) {
        Ok(c) => os.exit(0),
        Err(e) => { return UpdateError.Install("restarting {exe}: {e}"); },
    }
}

// ---------------------------------------------------------------- unpacking helpers

fn ioErr(view str what, fs.IoError e) : UpdateError {
    match e {
        PermissionDenied(p) => UpdateError.Install("no permission to write {p} ({what})"),
        _ => UpdateError.Install("{what}: {e}"),
    }
}

fn isElf(view List<u8> b) : bool { b.len() > 4 && b[0] == 127 && b[1] == 69 && b[2] == 76 && b[3] == 70 }

// linkStays reports whether a symbolic link at rel (a cleaned path inside
// a folder) pointing to target resolves inside that folder.
fn linkStays(view str rel, view str target) : bool {
    if target.isEmpty() || target.startsWith("/") || target.contains("\\") || target.contains("\0") { return false; }
    // the link's own folder depth, then each part of the target
    var depth = rel.split("/").len() - 1;
    for p in target.split("/") {
        if p == "" || p == "." { continue; }
        if p == ".." {
            depth -= 1;
            if depth < 0 { return false; }
        } else {
            depth += 1;
        }
    }
    true
}

// ---------------------------------------------------------------- Windows installer arguments (pure; tested)

// nsisArgs are an NSIS installer's arguments for an update, as Tauri
// passes them: the mode, /UPDATE, /R to start the app afterwards, and
// /ARGS with the app's own arguments.
fn nsisArgs(InstallMode mode, view List<str> appArgs) : List<str> {
    var a = List<str>();
    match mode {
        Passive => ref a.push("/P"),
        Quiet => ref a.push("/S"),
        BasicUi => {},
    }
    ref a.push("/UPDATE");
    if mode != InstallMode.BasicUi { ref a.push("/R"); }
    ref a.push("/ARGS");
    for x in appArgs { ref a.push(quoteArg(x)); }
    a
}

// msiArgs are msiexec's arguments for installing file, as Tauri passes
// them.
fn msiArgs(InstallMode mode, view str file, view List<str> appArgs) : List<str> {
    var a = List<str>();
    ref a.push("/i");
    ref a.push(quoteArg(file));
    ref a.push(match mode {
        Passive => "/passive",
        Quiet => "/quiet",
        BasicUi => "/qb+",
    });
    ref a.push("/promptrestart");
    ref a.push("AUTOLAUNCHAPP=True");
    var esc = List<str>();
    for x in appArgs { ref esc.push(msiPropertyArg(x)); }
    ref a.push("LAUNCHAPPARGS=\"{esc.join(" ")}\"");
    a
}

// quoteArg quotes an argument for a Windows command line when it needs
// it (CommandLineToArgvW's rules).
fn quoteArg(view str s) : str {
    if !s.isEmpty() && !s.contains(" ") && !s.contains("\t") && !s.contains("\"") { return s; }
    var b = StrBuf.new();
    ref b.writeChar('"');
    var slashes = 0;
    for i in 0..s.len() {
        let c = s.byteAt(i);
        if c == 92 {
            slashes += 1;
            continue;
        }
        if c == 34 {
            for k in 0..slashes * 2 + 1 { ref b.writeByte(92); }
        } else {
            for k in 0..slashes { ref b.writeByte(92); }
        }
        slashes = 0;
        ref b.writeByte(c);
    }
    for k in 0..slashes * 2 { ref b.writeByte(92); }
    ref b.writeChar('"');
    ref b.take()
}

// msiPropertyArg is one argument inside a quoted MSI property value:
// quotes doubled, and the whole in doubled quotes when it has a space or
// a quote (an empty one is "").
fn msiPropertyArg(view str s) : str {
    if s.isEmpty() { return "\"\""; }
    if !s.contains(" ") && !s.contains("\"") { return s; }
    "\"\"{s.replace("\"", "\"\"\"\"")}\"\""
}
