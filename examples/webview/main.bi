// A desktop app shell: the system's web view (std webview) showing a page
// that an HTTP server in this same process serves on loopback, from tasks
// that run while the UI's event loop owns the main thread. The page and
// the host talk both ways: window.ipc.postMessage(text) from the page is a
// Message event, w.eval(script) answers; the server's task reaches the UI
// thread through a Proxy.
//
//   bic run main.bi                 # until the window is closed
//   bic run main.bi --frameless     # no title bar: the page's own, dragged with startDrag
//   bic run main.bi --test          # the round trip below, then exit (CI)
//   bic build --gui main.bi         # Windows: no console window
//
// --test: the page fetches a greeting from the server (whose handler posts
// to the UI thread), says ready, the host evaluates a reply, the page
// answers it, tries a navigation the host's filter blocks, and reports it
// is still there; the host prints what it saw and exits 0 when all of it
// happened, 1 otherwise (or after 30 seconds without it), 3 when there is
// no web view on this system. Under Xvfb:
//
//   xvfb-run -a bic run main.bi --test

import std.webview;
import std.net;
import std.net.http;
import std.encoding.json;
import std.os;

const PAGE = r"<!doctype html>
<html>
<head>
<meta charset='utf-8'>
<title>bismuth: webview</title>
<style>
  body { font: 15px system-ui, sans-serif; margin: 0; background: #1e1e1e; color: #ddd; }
  #bar { height: 32px; display: none; align-items: center; padding: 0 12px; background: #2b2b2b; user-select: none; }
  main { padding: 16px 20px; }
  button { margin: 4px 6px 4px 0; padding: 6px 12px; }
  #log { white-space: pre-wrap; font: 13px ui-monospace, monospace; color: #9c9; }
</style>
</head>
<body>
<div id='bar'>bismuth: webview (drag me)</div>
<main>
  <h2>A page served by a task, in the system's web view</h2>
  <button data-cmd='minimize'>Minimize</button>
  <button data-cmd='toggleMaximize'>Maximize</button>
  <button data-cmd='geometry'>Geometry</button>
  <button data-cmd='title'>Set title</button>
  <button data-cmd='blocked'>Navigate off the origin</button>
  <button data-cmd='close'>Close</button>
  <div id='log'></div>
</main>
<script>
  const log = (s) => { document.getElementById('log').textContent += s + '\n'; };
  const send = (s) => window.ipc.postMessage(s);
  // the host calls this through eval
  window.fromHost = (s) => {
    log('host: ' + s);
    if (s.startsWith('pong')) {
      send('got ' + s);
      if (window.testing) {
        location.href = 'https://example.com/blocked';
        setTimeout(() => send('still here'), 500);
      }
    }
    if (s === 'frameless') document.getElementById('bar').style.display = 'flex';
  };
  document.getElementById('bar').addEventListener('mousedown', (e) => { if (e.button === 0) send('drag'); });
  document.querySelectorAll('button').forEach((b) => b.addEventListener('click', () => {
    if (b.dataset.cmd === 'blocked') { location.href = 'https://example.com/blocked'; return; }
    send(b.dataset.cmd);
  }));
  fetch('/api/hello').then((r) => r.text()).then((t) => send('ready ' + t));
</script>
</body>
</html>
";

struct Args {
    bool test;
    bool frameless;
}

fn parseArgs() : Args {
    var a = Args { test: false, frameless: false };
    for s in os.args() {
        if s == "--test" { a.test = true; }
        if s == "--frameless" { a.frameless = true; }
    }
    a
}

// ticker posts the time to the UI thread each second, from a task.
fn ticker(webview.Proxy proxy) {
    var n = 0;
    loop {
        if !sleep(1.s) { break; }
        n += 1;
        proxy.post("tick {n}");
    }
}

// watchdog ends a test that stalls.
fn watchdog(webview.Proxy proxy) {
    if sleep(30.s) { proxy.post("timeout"); }
}

fn main() {
    let args = parseArgs();
    let app = match webview.app() {
        Ok(a) => a,
        Err(e) => {
            eprint("webview: {e}");
            os.exit(3);
        },
    };
    let proxy = app.proxy();

    // the server: the page, and an endpoint whose handler (in a task) posts
    // to the UI thread
    var srv = http.Server.new();
    ref srv.get("/", req => http.Response.html(200, PAGE));
    ref srv.get("/api/hello", req => {
        proxy.post("hello served");
        http.Response.text(200, "hello from a task")
    });
    let l = net.tcpListen("127.0.0.1:0").expect("listen on loopback");
    let origin = "http://127.0.0.1:{l.port()}";
    let server = spawn srv.serve(l);
    let tick = args.test ? spawn watchdog(proxy) : spawn ticker(proxy);

    var blocked = "";
    let w = match app.open({
        title: "bismuth: webview",
        width: 900,
        height: 600,
        minWidth: 480,
        minHeight: 320,
        decorations: !args.frameless,
        background: webview.Color { r: 30, g: 30, b: 30 },
        url: "{origin}/",
        initScript: args.test ? "window.testing = true;" : "",
        devtools: !args.test,
        allowNavigation: url => {
            let ok = url.startsWith("{origin}/") || url == "about:blank";
            if !ok { blocked = url; }
            ok
        },
    }) {
        Ok(w) => w,
        Err(e) => {
            eprint("webview: {e}");
            os.exit(3);
        },
    };

    var greeting = "";
    var reply = "";
    var served = false;
    var stayed = false;
    var timedOut = false;
    app.run(e => {
        match e {
            Message(w, text) => {
                if text.startsWith("ready ") {
                    greeting = text.sub(6, text.len());
                    if args.frameless { w.eval("window.fromHost('frameless')"); }
                    w.eval("window.fromHost('pong 1')");
                } else if text.startsWith("got ") {
                    reply = text;
                } else if text == "still here" {
                    stayed = true;
                    if args.test { w.destroy(); }
                } else if text == "drag" {
                    w.startDrag();
                } else if text == "minimize" {
                    w.minimize();
                } else if text == "toggleMaximize" {
                    w.toggleMaximize();
                } else if text == "geometry" {
                    let g = w.geometry();
                    w.eval("window.fromHost({json.encode("{g}")})");
                } else if text == "title" {
                    w.setTitle("bismuth: webview, retitled");
                } else if text == "close" {
                    w.destroy();
                }
            },
            CloseRequested(w) => w.destroy(),
            Loaded(w, url) => if !args.test { print("loaded {url}"); },
            User(data) => {
                if data == "hello served" {
                    served = true;
                } else if data == "timeout" {
                    timedOut = true;
                    app.quit();
                } else {
                    for x in app.windows() { x.eval("window.fromHost({json.encode(data)})"); }
                }
            },
            _ => {},
        }
    });
    tick.cancel();
    server.cancel();
    if !args.test { return; }

    print("greeting: {greeting}");
    print("reply: {reply}");
    print("proxy: {served ? "the server's task reached the UI thread" : "nothing"}");
    print("navigation filter: blocked {blocked}");
    print("still on the page: {stayed}");
    let ok = !timedOut && greeting == "hello from a task" && reply == "got pong 1" && served
        && blocked == "https://example.com/blocked" && stayed;
    print(ok ? "webview: ok" : timedOut ? "webview: FAIL (timed out)" : "webview: FAIL");
    if !ok { os.exit(1); }
}
