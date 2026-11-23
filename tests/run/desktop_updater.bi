// std.desktop.updater: SemVer comparison, Tauri's static and dynamic
// manifests and the platform keys, endpoint variables, the Windows
// installers' arguments, minisign verification (a key made here, the
// signature in Tauri's base64 form) with a changed build refused, and the
// whole check and download against a local HTTP server: an endpoint that
// fails before one that answers, 204 for no update, a dynamic endpoint
// with {{target}} and {{current_version}}, a tampered build refused by
// download and by install before anything is written.
import std.crypto.minisign;
import std.desktop;
import std.desktop.updater;
import std.encoding.base64;
import std.net;
import std.net.http;

fn kind(view updater.UpdateError e) : str {
    match e {
        Http(w) => "Http",
        Status(c, u) => "Status {c}",
        Manifest(w) => "Manifest",
        Version(t) => "Version",
        NoPlatform(ks) => "NoPlatform {ks}",
        Signature(w) => "Signature",
        Install(w) => "Install",
        Unsupported(w) => "Unsupported",
    }
}

fn versions() {
    let cases = [
        ("1.0.0", "1.0.1", -1), ("1.2.0", "1.10.0", -1), ("2.0.0", "1.99.99", 1),
        ("1.0.0-alpha", "1.0.0", -1), ("1.0.0-alpha", "1.0.0-alpha.1", -1),
        ("1.0.0-alpha.1", "1.0.0-alpha.beta", -1), ("1.0.0-alpha.beta", "1.0.0-beta", -1),
        ("1.0.0-beta", "1.0.0-beta.2", -1), ("1.0.0-beta.2", "1.0.0-beta.11", -1),
        ("1.0.0-beta.11", "1.0.0-rc.1", -1), ("1.0.0-rc.1", "1.0.0", -1),
        ("v1.2.3", "1.2.3", 0), ("1.2.3+build.5", "1.2.3+other", 0), ("1.2", "1.2.0", 0), ("1", "1.0.1", -1),
    ];
    for c in cases {
        let got = updater.compareVersions(c.0, c.1).expect("compare {c.0} {c.1}");
        assert(got == c.2, "{c.0} vs {c.1}: {got}");
        let back = updater.compareVersions(c.1, c.0).expect("compare back");
        assert(back == -c.2, "{c.1} vs {c.0}: {back}");
    }
    print("versions: {cases.len} comparisons");
    let bad = ["", "x", "1.2.3.4", "01.2.3", "1.2.3-", "1.2.3-a..b", "1.2.3+", "1.2.3-01", "1.-2.3", "1.2.x"];
    for b in bad { assert(updater.parseVersion(b).isErr(), "{b:?} is not a version"); }
    print("not versions: {bad.len} refused");
    print("parsed: {updater.parseVersion(" v1.2.3-rc.1+abc ").expect("parse")}");
}

const STATIC = r"{'version':'v1.5.0','notes':'Fixes','pub_date':'2026-11-01T12:00:00Z','platforms':{
  'linux-x86_64': {'signature': 'S1', 'url': 'https://x/linux.AppImage'},
  'linux-x86_64-appimage': {'signature': 'S2', 'url': 'https://x/linux2.AppImage'},
  'windows-x86_64-nsis': {'signature': 'S3', 'url': 'https://x/setup.exe'},
  'darwin-aarch64': {'signature': 'S4', 'url': 'https://x/app.tar.gz'}}}";

const DYNAMIC = r"{'version': '1.5.0', 'notes': 'one build', 'url': 'https://x/d.AppImage', 'signature': 'S'}";

fn manifests() {
    let rel = updater.parseRelease(STATIC.replace("'", "\"")).expect("static manifest");
    print("static: {rel.version} {rel.notes:?} {rel.date} with {rel.platforms.len()} platforms");
    let (k1, a1) = updater.pick(rel, ["linux-x86_64-appimage", "linux-x86_64"]).expect("linux");
    print("  linux-x86_64-appimage first: {k1} {a1.url} {a1.signature}");
    let (k2, a2) = updater.pick(rel, ["darwin-aarch64-app", "darwin-aarch64"]).expect("darwin");
    print("  then the plain key: {k2} {a2.url}");
    match updater.pick(rel, ["linux-aarch64-appimage", "linux-aarch64"]) {
        Ok(x) => panic("linux-aarch64 is not in the manifest"),
        Err(e) => print("  missing: {kind(e)}"),
    }
    let dynRel = updater.parseRelease(DYNAMIC.replace("'", "\"")).expect("dynamic manifest");
    let (k3, a3) = updater.pick(dynRel, ["anything"]).expect("dynamic");
    print("dynamic: {dynRel.version} {k3:?} {a3.url}");
    let bads = [
        "not json",
        "[1, 2]",
        "\{\"notes\": \"no version\"\}",
        "\{\"version\": \"1.0.0\"\}",
        "\{\"version\": \"1.0.0\", \"platforms\": \{\"linux-x86_64\": \{\"url\": \"https://x\"\}\}\}",
    ];
    for b in bads {
        match updater.parseRelease(b) {
            Ok(r) => panic("{b} is not a manifest"),
            Err(e) => assert(kind(e) == "Manifest", "{b}: {e}"),
        }
    }
    print("not manifests: {bads.len} refused");

    let custom = updater.Config { endpoints: [], pubkey: "", currentVersion: "1.0.0", target: "my-target" };
    print("targets with Config.target: {updater.targets(custom)}");
    let msi = updater.Config { endpoints: [], pubkey: "", currentVersion: "1.0.0", installer: "msi" };
    let ts = updater.targets(msi);
    let plain = "{desktop.tauriOs()}-{desktop.tauriArch()}";
    assert(ts.len() == 2 && ts[0] == "{plain}-msi" && ts[1] == plain, "targets {ts}");
    print("targets: <os>-<arch>-<installer>, then <os>-<arch>");
    let c = updater.Config { endpoints: [], pubkey: "", currentVersion: "1.0.0+build.7", target: "linux-x86_64-appimage", installer: "appimage" };
    print("endpoint: {updater.endpointUrl("https://h/\{\{target\}\}/\{\{current_version\}\}?b=\{\{bundle_type\}\}", c)}");
    assert(updater.endpointUrl("\{\{arch\}\}", c) == desktop.tauriArch(), "arch");
}

fn windowsArgs() {
    let List<str> appArgs = ["--x", "a b"];
    print("nsis passive: {updater.nsisArgs(.Passive, appArgs).join(" ")}");
    print("nsis quiet: {updater.nsisArgs(.Quiet, []).join(" ")}");
    print("nsis basic: {updater.nsisArgs(.BasicUi, []).join(" ")}");
    print("msi passive: {updater.msiArgs(.Passive, "C:\\Temp\\x y\\a.msi", appArgs).join(" ")}");
    print("msi quiet: {updater.msiArgs(.Quiet, "C:\\a.msi", []).join(" ")}");
    print("quoted: {updater.quoteArg("a\\b")} | {updater.quoteArg("a \"b\"")} | {updater.quoteArg("c:\\with space\\")} | {updater.quoteArg("")}");
    assert(updater.linkStays("Contents/Frameworks/A.framework/A", "Versions/Current/A"), "a link inside");
    assert(updater.linkStays("Contents/x", "../Resources/y"), "a link up and in");
    assert(!updater.linkStays("Contents/x", "../../outside"), "a link out");
    assert(!updater.linkStays("Contents/x", "/etc/passwd"), "an absolute link");
    print("links: ok");
}

// payloadText is a stand-in build: 300 KB, so it comes in several reads.
fn payloadText() : str {
    var b = StrBuf.new();
    var i = 0;
    while b.len() < 300000 {
        ref b.write("line {i} of a pretend AppImage\n");
        i += 1;
    }
    ref b.take()
}

fn main() {
    versions();
    manifests();
    windowsArgs();

    // a release key, and the build signed with it as Tauri's CLI signs
    let sk = minisign.SecretKey.generate().expect("a key");
    let other = minisign.SecretKey.generate().expect("another key");
    let pub = base64.encode(sk.publicKey().encode().bytes());
    let text = payloadText();
    let payload = text.bytes();
    let sig = sk.sign(payload, "file:demo.AppImage").expect("sign");
    let sigTauri = base64.encode(sig.encode().bytes());
    var tampered = payload.clone();
    tampered[1000] = tampered[1000] ^ 1;
    let badText = core.strFromBytes(tampered.asSlice().data(), tampered.len());
    updater.verifyBytes(pub, payload, sigTauri).expect("the build verifies");
    updater.verifyBytes(sk.publicKey().encode(), payload, sig.encode()).expect("the files as minisign writes them verify");
    print("signature: verifies");
    print("changed build: {kind(updater.verifyBytes(pub, tampered, sigTauri).err() ?? updater.UpdateError.Http("verified"))}");
    let otherSig = base64.encode(other.sign(payload).expect("sign with another key").encode().bytes());
    print("another key's signature: {kind(updater.verifyBytes(pub, payload, otherSig).err() ?? updater.UpdateError.Http("verified"))}");
    print("a malformed key: {kind(updater.verifyBytes("nonsense", payload, sigTauri).err() ?? updater.UpdateError.Http("verified"))}");

    // the server
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let base = "http://127.0.0.1:{l.port()}";
    let keys = updater.targets(updater.Config { endpoints: [], pubkey: "", currentVersion: "1.0.0" });
    let latest = r"{'version': 'v1.5.0', 'notes': 'Fixes', 'pub_date': '2026-11-01T12:00:00Z', 'platforms': {
        'other-os-x86_64': {'signature': 'SIG', 'url': 'BASE/wrong.bin'},
        'KEY': {'signature': 'SIG', 'url': 'BASE/demo.bin'}}}".replace("'", "\"").replace("BASE", base).replace("KEY", keys[1]).replace("SIG", sigTauri);
    let badLatest = latest.replace("/demo.bin", "/bad.bin").replace("v1.5.0", "1.6.0");
    let dynamic = r"{'version': '1.5.0', 'url': 'BASE/demo.bin', 'signature': 'SIG'}".replace("'", "\"").replace("BASE", base).replace("SIG", sigTauri);
    var app = http.Server.new();
    ref app.get("/latest.json", req => http.Response.json(200, latest));
    ref app.get("/bad.json", req => http.Response.json(200, badLatest));
    ref app.get("/none", req => http.Response.new(204));
    ref app.get("/dyn/:target/:version", req => {
        let ok = (req.param("target") ?? "") == desktop.tauriOs() && (req.param("version") ?? "") == "1.0.0-beta.1";
        ok ? http.Response.json(200, dynamic) : http.Response.new(204)
    });
    ref app.get("/demo.bin", req => http.Response.new(200, text, "application/octet-stream"));
    ref app.get("/bad.bin", req => http.Response.new(200, badText, "application/octet-stream"));
    let server = spawn app.serve(l);

    // an endpoint that fails, then the static manifest
    let cfg = updater.Config { endpoints: ["{base}/missing.json", "{base}/latest.json"], pubkey: pub, currentVersion: "1.0.0" };
    let u = (await updater.check(cfg)).expect("check");
    if u == null { panic("no update found"); }
    print("update {u.version} from {u.currentVersion}: {u.notes:?}, {u.date}");
    assert(u.target == keys[1] && u.url == "{base}/demo.bin", "the build for this platform: {u.target} {u.url}");
    print("its build: <os>-<arch>, {desktop.baseName(u.url)}");
    let calls = Atomic<int>(0);
    let last = Atomic<int>(0);
    let total = Atomic<int>(0);
    let got = (await u.download((n, t) => {
        calls.add(1);
        last.store(n);
        total.store(t);
    })).expect("download");
    assert(got == payload, "the downloaded bytes");
    assert(calls.load() > 1 && last.load() == payload.len() && total.load() == payload.len(), "progress {calls.load()} {last.load()} {total.load()}");
    print("downloaded and verified: {got.len()} bytes, progress to the end");
    match u.install(tampered) {
        Ok => panic("a changed build was installed"),
        Err(e) => print("install of a changed build: {kind(e)}"),
    }

    // no update: the same version, a newer one, 204
    let same = updater.Config { endpoints: ["{base}/latest.json"], pubkey: pub, currentVersion: "1.5.0" };
    assert((await updater.check(same)).expect("check same") == null, "1.5.0 is current");
    let newer = updater.Config { endpoints: ["{base}/latest.json"], pubkey: pub, currentVersion: "2.0.0-beta.1" };
    assert((await updater.check(newer)).expect("check newer") == null, "2.0.0-beta.1 is newer");
    let none = updater.Config { endpoints: ["{base}/none"], pubkey: pub, currentVersion: "1.0.0" };
    assert((await updater.check(none)).expect("check 204") == null, "204");
    print("no update: same version, newer version, 204");

    // a dynamic endpoint, with its variables
    let dyn = updater.Config { endpoints: ["{base}/dyn/\{\{target\}\}/\{\{current_version\}\}"], pubkey: pub, currentVersion: "1.0.0-beta.1" };
    let du = (await updater.check(dyn)).expect("check dynamic");
    if du == null { panic("the dynamic endpoint gave no update"); }
    print("dynamic: {du.version}, target {du.target:?}, {desktop.baseName(du.url)}");
    assert((await du.download()).expect("download dynamic") == payload, "dynamic download");

    // a build that does not match its signature
    let bad = updater.Config { endpoints: ["{base}/bad.json"], pubkey: pub, currentVersion: "1.0.0" };
    let bu = (await updater.check(bad)).expect("check bad");
    if bu == null { panic("no 1.6.0"); }
    match await bu.download() {
        Ok(b) => panic("a tampered build was accepted"),
        Err(e) => print("tampered {bu.version}: {kind(e)}"),
    }

    // failures
    let gone = updater.Config { endpoints: ["{base}/missing.json"], pubkey: pub, currentVersion: "1.0.0" };
    print("only a 404: {kind((await updater.check(gone)).err() ?? updater.UpdateError.Install("ok"))}");
    let badVersion = updater.Config { endpoints: ["{base}/latest.json"], pubkey: pub, currentVersion: "one" };
    print("a bad current version: {kind((await updater.check(badVersion)).err() ?? updater.UpdateError.Install("ok"))}");

    server.cancel();
    (await server).or({});
}
