// screencast: ask xdg-desktop-portal for a screen to capture, as a
// screen-sharing host does on a Wayland (or X11) desktop, through
// std.os.dbus. The portal's ScreenCast API runs in four steps:
//
//   CreateSession   -> a session handle
//   SelectSources   -> which monitors or windows (the user picks in a dialog)
//   Start           -> the PipeWire streams: node ids, positions, sizes
//   OpenPipeWireRemote -> a descriptor to the PipeWire daemon (h)
//
// The first three are portal requests: the call returns a Request object
// at once, and the answer comes later as its Response signal, (u code,
// a{sv} results). The match rule is added before the call, at the path
// the portal will use (built from this connection's unique name and a
// handle_token), so the signal can't arrive before it is listened for.
//
//   bic run examples/screencast/main.bi
//
// Then hand the descriptor and node id to a PipeWire client
// (pw_context_connect_fd, pw_stream_connect with the node id) to receive
// frames.

import std.os.dbus;

const PORTAL = "org.freedesktop.portal.Desktop";
const PORTAL_PATH = "/org/freedesktop/portal/desktop";
const SCREENCAST = "org.freedesktop.portal.ScreenCast";
const REQUEST = "org.freedesktop.portal.Request";

// Source types and cursor modes (bit masks in the portal's properties).
const MONITOR = 1;
const WINDOW = 2;
const CURSOR_EMBEDDED = 2;
const CURSOR_METADATA = 4;

struct Portal {
    dbus.Conn bus;
    str sender;     // the unique name as the portal writes it in request paths

    // request calls a portal method that answers through a Request
    // object and returns the Response's results. token names the request
    // (handle_token, which request sets in options).
    async fn request(view self, str method, str token, List<dbus.Value> args, dbus.VarDict options) : dbus.Value ! dbus.DbusError {
        let path = "/org/freedesktop/portal/desktop/request/{self.sender}/{token}";
        let rule = dbus.Match { iface: REQUEST, member: "Response", path: path };
        await self.bus.addMatch(rule)?;
        var opts = options;
        ref opts.set("handle_token", dbus.Value.Str(token));
        var all = args;
        ref all.push(opts.value());
        let reply = await self.bus.callMethod(PORTAL, PORTAL_PATH, SCREENCAST, method, all)?;
        // portals older than 0.9 return another path: listen there too
        let got = reply.len > 0 ? reply[0].asStr() ?? path : path;
        var r = rule;
        if got != path {
            r.path = got;
            await self.bus.addMatch(r)?;
        }
        let resp = await self.bus.waitSignal(r, 0.s)?;
        await self.bus.removeMatch(r)?;
        let code = resp.body[0].asU32() ?? 2;
        if code != 0 {
            return dbus.DbusError.Remote("org.freedesktop.portal.Error", code == 1 ? "{method}: cancelled by the user" : "{method}: failed");
        }
        resp.body[1]
    }
}

async fn run() : void ! dbus.DbusError {
    let bus = await dbus.session()?;
    let p = Portal { bus: bus, sender: bus.uniqueName().sub(1, bus.uniqueName().len).replace(".", "_") };

    let props = await bus.getAllProperties(PORTAL, PORTAL_PATH, SCREENCAST)?;
    let types = props.get("AvailableSourceTypes")?.asU32() ?? u32(MONITOR);
    let cursors = props.get("AvailableCursorModes")?.asU32() ?? u32(0);
    print("ScreenCast portal version {props.get("version")?.asU32() ?? 0}, sources {types}, cursor modes {cursors}");

    var create = dbus.VarDict.new();
    ref create.set("session_handle_token", dbus.Value.Str("bismuth_session"));
    let created = await p.request("CreateSession", "bismuth_create", [], create)?;
    let session = created.get("session_handle")?.asStr() ?? "";
    print("session {session}");

    var select = dbus.VarDict.new();
    ref select.set("types", dbus.Value.Uint32(u32(MONITOR)));
    ref select.set("multiple", dbus.Value.Bool(false));
    if (cursors & u32(CURSOR_EMBEDDED)) != 0 { ref select.set("cursor_mode", dbus.Value.Uint32(u32(CURSOR_EMBEDDED))); }
    await p.request("SelectSources", "bismuth_select", [dbus.Value.ObjectPath(session)], select)?;

    let started = await p.request("Start", "bismuth_start", [dbus.Value.ObjectPath(session), dbus.Value.Str("")], dbus.VarDict.new())?;
    // streams: a(ua{sv}), a PipeWire node id and its properties each
    let streams = started.get("streams");
    if streams == null { return dbus.DbusError.Protocol("Start returned no streams"); }
    for s in streams.items() {
        let f = s.items();
        let size = f[1].get("size")?.items() ?? [];
        let w = size.len == 2 ? size[0].asInt() ?? 0 : 0;
        let h = size.len == 2 ? size[1].asInt() ?? 0 : 0;
        print("stream: PipeWire node {f[0].asU32() ?? 0}, {w}x{h}");
    }

    let remote = await bus.call(dbus.methodCall(PORTAL, PORTAL_PATH, SCREENCAST, "OpenPipeWireRemote",
        [dbus.Value.ObjectPath(session), dbus.VarDict.new().value()]))?;
    let fd = remote.body[0].asFd() ?? -1;
    print("PipeWire remote: descriptor {fd}");
    // ... connect PipeWire to fd and read the node's frames, then close
    // the session with org.freedesktop.portal.Session.Close on it.
    await bus.callMethod(PORTAL, session, "org.freedesktop.portal.Session", "Close")?;
}

fn main() {
    match await run() {
        Ok(x) => {},
        Err(e) => match e {
            Remote(name, text) => eprint("portal error {name}: {text}"),
            _ => eprint("screencast: {e}"),
        },
    }
}
