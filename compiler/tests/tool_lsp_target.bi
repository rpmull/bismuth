// tool_lsp_target: lsp/target_test.go — the target OS setting of the
// language server and the std it checks programs against.

import tests.t;
import tests.toolutil;
import mlsp.server;
import stdpack;
import std.encoding.json;

fn register(ref t.Suite s) {
    ref s.add("TestTargetSetting");
    ref s.add("TestTargetStd");
    ref s.add("TestTargetEsp");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestTargetSetting" { TestTargetSetting(ref tt); return true; }
    if name == "TestTargetStd" { TestTargetStd(ref tt); return true; }
    if name == "TestTargetEsp" { TestTargetEsp(ref tt); return true; }
    false
}

fn newServer() : server.Server {
    var o = server.Options { delayMs: 0, logPath: "", stdDir: "", stdSrc: "", embPaths: List<str>(), embSrcs: List<str>() };
    var k = 0;
    while k < stdpack.count() {
        ref o.embPaths.push(stdpack.path(k));
        ref o.embSrcs.push(stdpack.source(k));
        k += 1;
    }
    server.newServer(o)
}

fn TestTargetSetting(ref t.T tt) {
    var s = newServer();
    // this machine's OS (Go's runtime.GOOS: windows and darwin as they
    // are, linux for the rest)
    let want = toolutil.hostOS();
    let got = s.targetOS();
    if got != want { ref tt.errorf("default target \"{got}\", want this machine's \"{want}\""); }
    // in order: an unknown target keeps the one before it
    let cases = [
        ["\{\"target\":\"windows\"\}", "windows"],
        ["\{\"bismuth\":\{\"target\":\"macos\"\}\}", "darwin"],
        ["\{\"target\":\"plan9\"\}", "darwin"],
        ["\{\"target\":\"esp32c3\"\}", "esp32c3"],
        ["\{\"target\":\"ESP32S3-idf\"\}", "esp32s3-idf"],
        ["\{\"target\":\"esp32x9\"\}", "esp32s3-idf"],
        ["\{\"target\":\"\"\}", want],
    ];
    for c in cases {
        match json.parse(c[0]) {
            Ok(v) => {
                ref s.applySettings(v);
                if s.targetOS() != c[1] { ref tt.errorf("{c[0]}: target \"{s.targetOS()}\", want \"{c[1]}\""); }
            },
            Err(e) => { ref tt.errorf("{c[0]}: {e.message()}"); },
        }
    }
}

// A program for an ESP32 chip is checked with that chip's std: std.esp's
// devices, and in an ESP-IDF project (-idf) std.net too.
fn TestTargetEsp(ref t.T tt) {
    let dir = toolutil.tempDir();
    let head = "import std.esp.gpio;\nimport std.esp.watchdog;\n";
    let body = "\{ let led = gpio.output(2); led.toggle(); watchdog.start(5.s); \}\n";
    let cases = [
        ["esp32", "{head}fn main() {body}", ""],
        ["esp32c6", "{head}fn main() {body}", ""],
        ["esp32c3-idf", "{head}import std.net.http;\n@cname(\"app_main\") export c fn appMain() {body}async fn get() : str \{ let r = await http.get(\"http://a\"); r.isOk() ? \"y\" : \"n\" \}\n", ""],
        ["linux", "{head}fn main() {body}", "error"],
    ];
    for c in cases {
        var s = newServer();
        s.target = c[0];
        let a = ref s.analyzeText("{dir}/main.bi", c[1], true, false);
        var errors = "";
        for i in 0..a.dMsg.len() {
            if !a.dWarn[i] { errors = "{errors} {a.dFile[i]}:{a.dLine[i]}: {a.dMsg[i]}"; }
        }
        if (errors == "") != (c[2] == "") { ref tt.errorf("{c[0]}: errors [{errors}]"); }
    }
    toolutil.removeAll(dir);
}

// Programs are checked against the target's std: os.pid() resolves through
// the per-OS file of that target.
fn TestTargetStd(ref t.T tt) {
    let src = "import std.os;\nfn main() \{ print(\"\{os.pid()\}\"); \}\n";
    let dir = toolutil.tempDir();
    let path = "{dir}/main.bi";
    for target in ["linux", "windows", "darwin"] {
        var s = newServer();
        s.target = target;
        let a = ref s.analyzeText(path, src, true, false);
        var i = 0;
        while i < a.dMsg.len() {
            if !a.dWarn[i] { ref tt.errorf("{target}: {a.dFile[i]}:{a.dLine[i]}:{a.dCol[i]}: {a.dMsg[i]}"); }
            i += 1;
        }
        let other = if target == "windows" { "std/os/os_unix.bi" } else { "std/os/os_windows.bi" };
        let fi = a.files.get(other);
        if (fi >= 0 && !a.fileMissing[fi]) || a.c.tr.fileNames.contains(other) { ref tt.errorf("{target}: analysis loaded {other}"); }
    }
    toolutil.removeAll(dir);
}
