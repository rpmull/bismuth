// examples/screencast against a stand-in for xdg-desktop-portal: a
// private dbus-daemon (configured in $BI_DBUS_DIR, listening on an abstract
// socket: no path to outgrow sun_path), a connection here
// that owns org.freedesktop.portal.Desktop and answers the ScreenCast
// calls as the portal does (requests answered by Response signals, a
// pipe for OpenPipeWireRemote), and the example run with $BI_BIC
// (`bic run`) as a client of that bus. Prints "skip: no dbus-daemon"
// where there is none.
import std.os;
import std.os.dbus;
import std.os.process;
import std.io.fs;

@cname("pipe") extern c fn cPipe(*i32 fds) : i32;
@cname("close") extern c fn cClose(i32 fd) : i32;

const DESKTOP = "/org/freedesktop/portal/desktop";
const SCREENCAST = "org.freedesktop.portal.ScreenCast";

const CONFIG = r"<!DOCTYPE busconfig PUBLIC `-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN`
 `http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd`>
<busconfig>
  <type>session</type>
  <listen>unix:abstract=bismuth-portal-test-PID</listen>
  <auth>EXTERNAL</auth>
  <policy context=`default`>
    <allow send_destination=`*` eavesdrop=`true`/>
    <allow eavesdrop=`true`/>
    <allow own=`*`/>
  </policy>
</busconfig>
";

fn opts(view dbus.Message m) : dbus.Value { m.body[m.body.len - 1] }

// answer replies to a portal request with its Request object's path and
// then sends that object's Response signal to the caller.
async fn answer(dbus.Conn p, view dbus.Message m, view dbus.Value results) : void ! dbus.DbusError {
    let token = opts(m).get("handle_token")?.asStr() ?? "t";
    let sender = m.sender.sub(1, m.sender.len).replace(".", "_");
    let path = "/org/freedesktop/portal/desktop/request/{sender}/{token}";
    await p.reply(m, [dbus.Value.ObjectPath(path)])?;
    var sig = dbus.signal(path, "org.freedesktop.portal.Request", "Response", [dbus.Value.Uint32(0), results]);
    sig.destination = m.sender;
    await p.send(sig)?;
}

// serve plays the portal until the session is closed.
async fn serve(dbus.Conn p) : void ! dbus.DbusError {
    var session = "";
    loop {
        let m = await p.receive(60.s)?;
        if !m.isCall() { continue; }
        if m.is("org.freedesktop.DBus.Properties", "GetAll") {
            var d = dbus.VarDict.new();
            ref d.set("AvailableSourceTypes", dbus.Value.Uint32(3));
            ref d.set("AvailableCursorModes", dbus.Value.Uint32(7));
            ref d.set("version", dbus.Value.Uint32(5));
            await p.reply(m, [d.value()])?;
        } else if m.is(SCREENCAST, "CreateSession") {
            let sender = m.sender.sub(1, m.sender.len).replace(".", "_");
            let st = opts(m).get("session_handle_token")?.asStr() ?? "s";
            session = "/org/freedesktop/portal/desktop/session/{sender}/{st}";
            print("portal: CreateSession {m.signature} token {opts(m).get("handle_token")?.str() ?? "-"}");
            var r = dbus.VarDict.new();
            ref r.set("session_handle", dbus.Value.Str(session));
            await answer(p, m, r.value())?;
        } else if m.is(SCREENCAST, "SelectSources") {
            let o = opts(m);
            print("portal: SelectSources {m.signature} on the session {(m.body[0].asStr() ?? "") == session}: types {o.get("types")?.str() ?? "-"} multiple {o.get("multiple")?.str() ?? "-"} cursor_mode {o.get("cursor_mode")?.str() ?? "-"}");
            await answer(p, m, dbus.VarDict.new().value())?;
        } else if m.is(SCREENCAST, "Start") {
            print("portal: Start {m.signature} parent '{m.body[1].asStr() ?? "?"}'");
            var props = dbus.VarDict.new();
            ref props.set("position", dbus.Value.Struct([dbus.Value.Int32(0), dbus.Value.Int32(0)]));
            ref props.set("size", dbus.Value.Struct([dbus.Value.Int32(1920), dbus.Value.Int32(1080)]));
            ref props.set("source_type", dbus.Value.Uint32(1));
            let stream = dbus.Value.Struct([dbus.Value.Uint32(42), props.value()]);
            var r = dbus.VarDict.new();
            ref r.set("streams", dbus.array("(ua\{sv\})", [stream]));
            await answer(p, m, r.value())?;
        } else if m.is(SCREENCAST, "OpenPipeWireRemote") {
            print("portal: OpenPipeWireRemote {m.signature}");
            var [2]i32 fds;
            unsafe { cPipe(mem.cast<i32>(mem.addr(fds))); }
            await p.reply(m, [dbus.Value.Fd(fds[0])])?;
            unsafe {
                cClose(fds[0]);
                cClose(fds[1]);
            }
        } else if m.is("org.freedesktop.portal.Session", "Close") {
            print("portal: Session.Close on the session {m.path == session}");
            await p.reply(m)?;
            return;
        } else {
            await p.replyError(m, "org.freedesktop.DBus.Error.UnknownMethod", "no {m.member}")?;
        }
    }
}

fn main() {
    let dir = os.env("BI_DBUS_DIR") ?? "/tmp/bismuth-dbus-{os.pid()}";
    let bic = os.env("BI_BIC") ?? "bic";
    let example = os.env("BI_EXAMPLE") ?? "../../examples/screencast/main.bi";
    if fs.makeDir(dir).isErr() && !fs.exists(dir) { panic("cannot make {dir}"); }
    fs.write("{dir}/portal.conf", CONFIG.replace("`", "\"").replace("PID", "{os.pid()}")).expect("config");
    let started = process.start(["dbus-daemon", "--nofork", "--print-address=1", "--config-file={dir}/portal.conf"], { stdout: .pipe, stderr: .discard });
    let daemon = match started {
        Ok(c) => c,
        Err(e) => {
            print("skip: no dbus-daemon");
            return;
        },
    };
    var out = List<u8>();
    while !out.contains(10) {
        if daemon.readStdout(ref out).expect("daemon output") == 0 { break; }
    }
    let addr = unsafe { core.strFromBytes(mem.cast<u8>(out.asSlice().data()), out.len) }.trim();
    if addr == "" {
        // it exits so when the socket path passes 107 bytes
        print("dbus-daemon printed no address (listening on {dir}/portal-bus)");
        daemon.wait().expect("wait");
        return;
    }

    let p = (await dbus.connect(addr)).expect("connect");
    print("portal name: {(await p.requestName("org.freedesktop.portal.Desktop", u32(dbus.NAME_DO_NOT_QUEUE))).expect("name")}");
    let server = spawn serve(p);
    var o = process.Options { stdout: .pipe, stderr: .pipe };
    ref o.setEnv("DBUS_SESSION_BUS_ADDRESS", addr);
    let r = process.run([bic, "run", "--no-lint", example], o).expect("run the example");
    for line in r.stdout.lines() {
        // the descriptor's number is the system's choice
        print(line.startsWith("PipeWire remote: descriptor ") ? "example: PipeWire remote: a descriptor {line.sub(28, line.len).parseInt().or(-1) >= 0}" : "example: {line}");
    }
    if r.stderr != "" { print("example stderr: {r.stderr.trim()}"); }
    match await server {
        Ok(x) => print("portal: done"),
        Err(e) => print("portal: {e}"),
    }
    daemon.kill().expect("kill");
    daemon.wait().expect("wait");
}
