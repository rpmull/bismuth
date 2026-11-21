// std.os.dbus against a real bus: a private dbus-daemon listening in
// $BI_DBUS_DIR on a socket file and on an abstract socket. Two
// connections talk through it: names, method calls and replies, errors,
// signals through match rules, properties, and a descriptor passed with a
// reply. Run as `session.bi child`, it is a third client that finds the
// bus through DBUS_SESSION_BUS_ADDRESS. Prints "skip: no dbus-daemon"
// where there is none (and on systems without the transport).
import std.os;
import std.os.dbus;
import std.os.process;
import std.io.fs;

@cname("pipe") extern c fn cPipe(*i32 fds) : i32;
@cname("write") extern c fn cWrite(i32 fd, *u8 p, int n) : int;
@cname("read") extern c fn cRead(i32 fd, *u8 p, int n) : int;
@cname("close") extern c fn cClose(i32 fd) : i32;

const NAME = "org.bismuth.Test";
const PATH = "/org/bismuth/Test";
const IFACE = "org.bismuth.Test";

const CONFIG = r"<!DOCTYPE busconfig PUBLIC `-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN`
 `http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd`>
<busconfig>
  <type>session</type>
  <listen>unix:path=DIR/bus</listen>
  <listen>unix:abstract=bismuth-dbus-test-PID</listen>
  <auth>EXTERNAL</auth>
  <policy context=`default`>
    <allow send_destination=`*` eavesdrop=`true`/>
    <allow eavesdrop=`true`/>
    <allow own=`*`/>
  </policy>
</busconfig>
";

// serve answers calls on the service connection until Quit: Echo, the
// properties of org.bismuth.Test (Volume u, read-write; Name s), GetPipe
// (a descriptor to read from) and errors for anything else.
async fn serve(dbus.Conn a) : int ! dbus.DbusError {
    var volume = u32(3);
    var calls = 0;
    loop {
        let m = await a.receive(10.s)?;
        if !m.isCall() { continue; }
        calls += 1;
        if m.is(IFACE, "Echo") {
            await a.reply(m, m.body)?;
        } else if m.is(IFACE, "Quit") {
            await a.reply(m)?;
            return calls;
        } else if m.is(IFACE, "GetPipe") {
            var [2]i32 fds;
            unsafe {
                cPipe(mem.cast<i32>(mem.addr(fds)));
                let text = "hello through a descriptor";
                cWrite(fds[1], text.cstr(), text.len);
                cClose(fds[1]);
            }
            await a.reply(m, [dbus.Value.Fd(fds[0])])?;
            unsafe { cClose(fds[0]); }
        } else if m.is("org.freedesktop.DBus.Properties", "Get") {
            let prop = m.body[1].asStr() ?? "";
            if prop == "Volume" {
                await a.reply(m, [dbus.variant(dbus.Value.Uint32(volume))])?;
            } else if prop == "Name" {
                await a.reply(m, [dbus.variant(dbus.Value.Str("bismuth"))])?;
            } else {
                await a.replyError(m, "org.freedesktop.DBus.Error.UnknownProperty", "no property {prop}")?;
            }
        } else if m.is("org.freedesktop.DBus.Properties", "Set") {
            let prop = m.body[1].asStr() ?? "";
            let v = m.body[2].asU32();
            if prop == "Volume" && v != null {
                volume = v;
                await a.reply(m)?;
                await a.emit(PATH, "org.freedesktop.DBus.Properties", "PropertiesChanged", [
                    dbus.Value.Str(IFACE), propsDict(volume), dbus.strs([]),
                ])?;
            } else {
                await a.replyError(m, "org.freedesktop.DBus.Error.PropertyReadOnly", "{prop} can't be set to that")?;
            }
        } else if m.is("org.freedesktop.DBus.Properties", "GetAll") {
            await a.reply(m, [propsDict(volume)])?;
        } else {
            await a.replyError(m, "org.freedesktop.DBus.Error.UnknownMethod", "no method {m.iface}.{m.member}")?;
        }
    }
}

fn propsDict(u32 volume) : dbus.Value {
    var d = dbus.VarDict.new();
    ref d.set("Volume", dbus.Value.Uint32(volume));
    ref d.set("Name", dbus.Value.Str("bismuth"));
    d.value()
}

fn readFd(i32 fd) : str unsafe {
    var [64]u8 buf;
    let n = cRead(fd, mem.cast<u8>(mem.addr(buf)), 64);
    cClose(fd);
    n > 0 ? core.strFromBytes(mem.cast<u8>(mem.addr(buf)), n) : ""
}

fn showErr(str what, dbus.DbusError e) {
    match e {
        Remote(name, text) => print("{what}: error {name}: {text}"),
        _ => print("{what}: {e}"),
    }
}

async fn run(str pathAddr, str abstractAddr) : void ! dbus.DbusError {
    let a = await dbus.connect(pathAddr)?;
    let b = await dbus.connect(abstractAddr)?;
    print("connected: unique names {a.uniqueName().startsWith(":1.")} {b.uniqueName().startsWith(":1.")} differ {a.uniqueName() != b.uniqueName()}, fds {a.canPassFds()} {b.canPassFds()}, guid {a.guid().len}");
    // the bus says NameAcquired for the unique name first
    let first = await a.receive(5.s)?;
    print("first message: {first.member} for {(first.body[0].asStr() ?? "") == a.uniqueName()}");
    let bFirst = await b.receive(5.s)?;
    print("b's first: {bFirst.member} for {(bFirst.body[0].asStr() ?? "") == b.uniqueName()}");

    print("request name: {await a.requestName(NAME, u32(dbus.NAME_DO_NOT_QUEUE))?}");
    print("again: {await a.requestName(NAME, u32(dbus.NAME_DO_NOT_QUEUE))?}");
    print("b asks: {await b.requestName(NAME, u32(dbus.NAME_DO_NOT_QUEUE))?}");
    print("owner is a: {await b.nameOwner(NAME)? == a.uniqueName()}");
    let names = await b.listNames()?;
    print("listed: {names.contains(NAME)} {names.contains("org.freedesktop.DBus")}");

    // a call answered without a second task: send, serve one, then wait
    let serial = await b.send(dbus.methodCall(NAME, PATH, IFACE, "Echo", [dbus.Value.Str("ping"), dbus.Value.Int32(42)]))?;
    let call = await a.waitSignal({ kind: "method_call", member: "Echo" }, 5.s)?;
    print("a got {call.member} from b {call.sender == b.uniqueName()} serial {call.serial == serial}: {call.body.map(v => v.str()).join(", ")}");
    await a.reply(call, [dbus.Value.Str("pong")])?;
    let ret = await b.waitReply(serial, 5.s)?;
    print("b got {ret.body[0].str()}");

    // signals
    await b.addMatch({ iface: IFACE, member: "Tick" })?;
    await b.addMatch({ iface: "org.freedesktop.DBus.Properties", member: "PropertiesChanged", path: PATH })?;
    await a.emit(PATH, IFACE, "Other", [dbus.Value.Int32(0)])?;
    await a.emit(PATH, IFACE, "Tick", [dbus.Value.Uint64(1)])?;
    await a.emit(PATH, IFACE, "Tick", [dbus.Value.Uint64(2)])?;
    for i in 0..2 {
        let t = await b.waitSignal({ iface: IFACE, member: "Tick" }, 5.s)?;
        print("tick {t.body[0].asU64() ?? 0} from {t.sender == a.uniqueName()} at {t.path}");
    }

    // a receive loop over a subscription
    let ticks = await b.subscribe({ iface: IFACE, member: "Tock" })?;
    for i in 3..6 { await a.emit(PATH, IFACE, "Tock", [dbus.Value.Int32(i32(i))])?; }
    var seen = List<int>();
    for m in ticks {
        ref seen.push(m.body[0].asInt() ?? -1);
        if seen.len == 3 { break; }
    }
    print("tocks {seen}");

    // the service on a task of its own from here on
    let server = spawn serve(a);
    let echo = await b.callMethod(NAME, PATH, IFACE, "Echo", [dbus.Value.Str("x"), dbus.Value.Bool(true)])?;
    print("echo: {echo.map(v => v.str()).join(", ")}");
    print("Volume {(await b.getProperty(NAME, PATH, IFACE, "Volume")?).str()}");
    await b.setProperty(NAME, PATH, IFACE, "Volume", dbus.Value.Uint32(7))?;
    let changed = await b.waitSignal({ member: "PropertiesChanged" }, 5.s)?;
    print("changed: {changed.body[1].get("Volume")?.asU32() ?? 0}");
    let all = await b.getAllProperties(NAME, PATH, IFACE)?;
    print("all: Volume {all.get("Volume")?.str() ?? "?"} Name {all.get("Name")?.str() ?? "?"}");
    match await b.setProperty(NAME, PATH, IFACE, "Name", dbus.Value.Str("other")) {
        Ok(x) => print("set Name: unexpected ok"),
        Err(e) => showErr("set Name", e),
    }
    match await b.callMethod(NAME, PATH, IFACE, "Nope") {
        Ok(x) => print("Nope: unexpected ok"),
        Err(e) => showErr("Nope", e),
    }
    match await b.callMethod("org.bismuth.Missing", "/", "org.bismuth.Missing", "Hi") {
        Ok(x) => print("Missing: unexpected ok"),
        Err(e) => print("Missing: {e.name()}"),
    }
    let piped = await b.call(dbus.methodCall(NAME, PATH, IFACE, "GetPipe"))?;
    let fd = piped.body[0].asFd() ?? -1;
    print("descriptor: {piped.signature} {piped.fds.len} {fd >= 0}: {readFd(fd)}");
    await b.callMethod(NAME, PATH, IFACE, "Quit")?;
    print("served {await server?} calls");

    match await b.receive(50.ms) {
        Ok(m) => print("unexpected {m}"),
        Err(e) => print("nothing more: {e}"),
    }
    print("release: {await a.releaseName(NAME)?}");
    a.close();
    match await a.listNames() {
        Ok(x) => print("closed: unexpected ok"),
        Err(e) => print("closed: {e}"),
    }
}

// child connects through DBUS_SESSION_BUS_ADDRESS and pings the bus.
async fn child() : void ! dbus.DbusError {
    let c = await dbus.session()?;
    let id = await c.callMethod("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus.Peer", "GetMachineId")?;
    print("child: session bus {c.uniqueName().startsWith(":1.")}, machine id {(id[0].asStr() ?? "").len}");
}

fn main() {
    let args = os.args();
    if args.len > 1 && args[1] == "child" {
        (await child()).expect("child");
        return;
    }
    let dir = os.env("BI_DBUS_DIR") ?? "/tmp/bismuth-dbus-{os.pid()}";
    if fs.makeDir(dir).isErr() && !fs.exists(dir) { panic("cannot make {dir}"); }
    fs.write("{dir}/bus.conf", CONFIG.replace("`", "\"").replace("DIR", dir).replace("PID", "{os.pid()}")).expect("config");
    let started = process.start(["dbus-daemon", "--nofork", "--print-address=1", "--config-file={dir}/bus.conf"], { stdout: .pipe, stderr: .discard });
    let daemon = match started {
        Ok(c) => c,
        Err(e) => {
            print("skip: no dbus-daemon");
            return;
        },
    };
    var out = List<u8>();
    while !out.contains(10) {
        let n = daemon.readStdout(ref out).expect("daemon output");
        if n == 0 { break; }
    }
    let line = unsafe { core.strFromBytes(mem.cast<u8>(out.asSlice().data()), out.len) }.trim();
    let addrs = line.split(";");
    if addrs.len < 2 {
        print("dbus-daemon printed '{line}'");
        return;
    }
    let pathAddr = addrs.find(a => a.startsWith("unix:path=")) ?? "";
    let absAddr = addrs.find(a => a.startsWith("unix:abstract=")) ?? "";
    match await run(pathAddr, absAddr) {
        Ok(x) => {},
        Err(e) => match e {
            Unsupported(w) => print("skip: no dbus-daemon ({w})"),
            _ => print("failed: {e}"),
        },
    }
    var opts = process.Options { stdout: .pipe, stderr: .pipe };
    ref opts.setEnv("DBUS_SESSION_BUS_ADDRESS", pathAddr);
    let r = process.run([args[0], "child"], opts).expect("child");
    printRaw(r.stdout);
    if !r.status.success() { print("child: {r.status} {r.stderr}"); }
    daemon.kill().expect("kill");
    daemon.wait().expect("wait");
}
