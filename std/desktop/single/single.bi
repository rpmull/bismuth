// single: one running instance of an app per user, as Tauri's
// single-instance plugin keeps it. The first launch becomes the primary;
// a later launch hands its arguments and working folder to the primary
// and is told to exit, so opening a file or a link from the desktop
// reaches the window already open.
//
//     match single.acquire("dev.example.demo")? {
//         Secondary => os.exit(0),            // the primary has our arguments
//         Primary(p) => {
//             let app = webview.app()?;
//             p.forward(app.proxy());         // each later launch as an Event.User
//             app.run(e => match e {
//                 User(data) => {
//                     let m = single.decode(data);
//                     if m != null { w.show(); w.focus(); openArgs(m.args, m.cwd); }
//                 },
//                 _ => {},
//             });
//         },
//     }
//
// Without a web view, p.messages() is a Chan<Message> to receive from
// (`for m in p.messages()` in a task).
//
// On Linux and macOS the primary holds an flock(2) lock on
// <dir>/<appId>.lock and listens on the Unix socket <dir>/<appId>.sock,
// where <dir> is $XDG_RUNTIME_DIR (Linux) or $TMPDIR (macOS) when set,
// else /tmp with the user id in the names (<appId>-<uid>.lock). The lock
// goes with the process however it ends, so a socket left by a crashed
// primary is found stale and replaced. On Windows the primary owns the
// named mutex Local\<appId> (one per user session) and serves the named
// pipe \\.\pipe\<appId>-<user>, local clients only.
//
// A launch sends one frame: "BSI1", a little-endian u32 length and a
// JSON object {"args": [...], "cwd": "..."}; the primary answers one
// byte, 1, once it has the message.

import std.encoding.json;
import std.os;
import std.time;
import std.webview;
import std.desktop;

enum SingleError {
    BadAppId(str id),       // not a desktop.validAppId
    NoAnswer(str why),      // another instance holds the lock but did not take the arguments in time
    Io(str why),
}

// Message is what a later launch hands the primary: its arguments, as
// os.args() gives them (the program first), and its working folder.
struct Message {
    List<str> args;
    str cwd;
}

struct Options {
    List<str>? args = null;     // what to send if this launch is not the primary; null: os.args()
    Duration timeout = 5.s;     // how long a later launch tries to reach the primary
}

enum Instance {
    Primary(Primary p),     // this is the first instance: keep it, and read its messages
    Secondary,              // another instance has this launch's arguments: exit
}

// Primary is the running instance's side. Copies share it.
struct Primary {
    priv Chan<Message> ch;
    priv *SysState st;

    // messages are the later launches, in order. Read them, or call
    // forward: a launch waits for a slot when 64 are unread.
    fn messages(view self) : Chan<Message> { self.ch }

    // forward posts each later launch to a web view's UI thread as
    // Event.User(data), which decode turns back into the Message.
    fn forward(view self, webview.Proxy proxy) {
        let t = spawn forwardTask(self.ch, proxy);
        t.detach();
    }

    // release stops being the primary: the next launch becomes it. The
    // process ending does the same.
    fn release(view self) { unsafe { sysRelease(self.st); } }
}

// USER_PREFIX starts the Event.User data that forward posts.
const USER_PREFIX = "std.desktop.single:";

async fn forwardTask(Chan<Message> ch, webview.Proxy proxy) {
    for m in ch { proxy.post("{USER_PREFIX}{messageJson(m)}"); }
}

// decode is the Message in an Event.User's data that forward posted, or
// null for other data.
fn decode(view str data) : Message? {
    if !data.startsWith(USER_PREFIX) { return null; }
    parseMessage(data.sub(USER_PREFIX.len(), data.len()))
}

// acquire makes this process the app's primary instance, or hands
// o.args and the working folder to the primary that is running and
// returns Secondary. It blocks (up to o.timeout while it waits for a
// primary to answer); call it at the start of main.
fn acquire(str appId, Options o = {}) : Instance ! SingleError {
    if !desktop.validAppId(appId) { return SingleError.BadAppId(appId); }
    let m = Message { args: o.args ?? os.args(), cwd: os.currentDir().or("") };
    let ch = Chan<Message>.new(64);
    match sysAcquire(appId, ch) {
        Ok(st) => {
            if st != null { return Instance.Primary(Primary { ch: ch, st: st }); }
        },
        Err(e) => { return e; },
    }
    sysSend(appId, frame(m), o.timeout)?;
    Instance.Secondary
}

// ---------------------------------------------------------------- the frame

const MAGIC = "BSI1";
const MAX_FRAME = 1048576;      // 1 MiB of arguments

fn messageJson(view Message m) : str {
    var args = List<json.Value>();
    for a in m.args { ref args.push(json.Value.Str(a)); }
    var o = json.object();
    ref o.set("args", json.Value.Array(args));
    ref o.set("cwd", json.Value.Str(m.cwd));
    json.stringify(o)
}

// parseMessage reads a frame's JSON, or null when it is not a Message.
fn parseMessage(view str text) : Message? {
    let v = json.parse(text).or(json.Value.Null);
    if !v.isObject() { return null; }
    let a = v.get("args");
    if a == null { return null; }
    var args = List<str>();
    for x in a.items() {
        let s = x.str();
        if s == null { return null; }
        ref args.push(s);
    }
    Message { args: args, cwd: v.get("cwd")?.str() ?? "" }
}

// frame is m as sent: the magic, the length and the JSON.
fn frame(view Message m) : List<u8> {
    let body = messageJson(m);
    var out = List<u8>.withCapacity(body.len() + 8);
    for i in 0..4 { ref out.push(MAGIC.byteAt(i)); }
    let n = body.len();
    for i in 0..4 { ref out.push(u8((n >> (i * 8)) & 255)); }
    for i in 0..n { ref out.push(body.byteAt(i)); }
    out
}

// frameLength is the JSON's length a frame's 8-byte head announces, or
// null when the head is not one (or announces more than MAX_FRAME).
fn frameLength(view List<u8> head) : int? {
    if head.len() < 8 { return null; }
    for i in 0..4 {
        if head[i] != MAGIC.byteAt(i) { return null; }
    }
    var n = 0;
    for i in 0..4 { n = n | (int(head[4 + i]) << (i * 8)); }
    n > MAX_FRAME ? null : n
}

fn bytesText(view List<u8> b) : str unsafe { core.strFromBytes(b.asSlice().data(), b.len) }
