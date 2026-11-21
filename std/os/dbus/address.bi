// Bus addresses: "transport:key=value,key=value", several separated by
// ';' to be tried in order, values escaped as %xx. This side connects to
// unix:path=/run/user/1000/bus and unix:abstract=/tmp/dbus-XXXX (a Linux
// abstract socket); guid= is accepted and ignored.

import std.io.fs;
import std.os;

// Address is one parsed bus address.
struct Address {
    str transport;
    List<AddressParam> params;

    // get is the (unescaped) value of key, or null.
    fn get(view self, view str key) : str? {
        for p in self.params { if p.key == key { return p.value; } }
        null
    }

    fn format(view self, ref StrBuf b, str spec) {
        ref b.write(self.transport);
        ref b.writeByte(58);
        var i = 0;
        for p in self.params {
            if i > 0 { ref b.writeByte(44); }
            ref b.write(p.key);
            ref b.writeByte(61);
            ref b.write(escapeAddressValue(p.value));
            i += 1;
        }
    }
}

struct AddressParam {
    str key;
    str value;
}

// parseAddresses parses a ';'-separated list of addresses.
fn parseAddresses(str text) : List<Address> ! DbusError {
    var out = List<Address>();
    for part in text.split(";") {
        if part == "" { continue; }
        let colon = part.find(":");
        if colon == null || colon == 0 { return DbusError.Address("no transport in '{part}'"); }
        var a = Address { transport: part.sub(0, colon), params: List<AddressParam>() };
        let rest = part.sub(colon + 1, part.len);
        if rest != "" {
            for kv in rest.split(",") {
                let eq = kv.find("=");
                if eq == null || eq == 0 { return DbusError.Address("bad key=value '{kv}' in '{part}'"); }
                let key = kv.sub(0, eq);
                if a.get(key) != null { return DbusError.Address("'{key}' twice in '{part}'"); }
                let value = unescapeAddressValue(kv.sub(eq + 1, kv.len))?;
                ref a.params.push(AddressParam { key: key, value: value });
            }
        }
        ref out.push(a);
    }
    if out.len == 0 { return DbusError.Address("empty bus address"); }
    out
}

fn hexVal(u8 c) : int {
    if c >= 48 && c <= 57 { return int(c) - 48; }
    if c >= 97 && c <= 102 { return int(c) - 87; }
    if c >= 65 && c <= 70 { return int(c) - 55; }
    -1
}

fn unescapeAddressValue(view str s) : str ! DbusError unsafe {
    if s.find("%") == null { return s; }
    var b = StrBuf.withCapacity(s.len);
    let p = s.cstr();
    var i = 0;
    while i < s.len {
        let c = p[i];
        if c == 37 {
            if i + 2 >= s.len { return DbusError.Address("bad escape in '{s}'"); }
            let hi = hexVal(p[i + 1]);
            let lo = hexVal(p[i + 2]);
            if hi < 0 || lo < 0 { return DbusError.Address("bad escape in '{s}'"); }
            ref b.writeByte(u8.wrap(hi * 16 + lo));
            i += 3;
        } else {
            ref b.writeByte(c);
            i += 1;
        }
    }
    ref b.take()
}

// escapeAddressValue escapes every byte but [-0-9A-Za-z_/.\*] as %xx,
// for building an address from a path.
fn escapeAddressValue(view str s) : str unsafe {
    var b = StrBuf.withCapacity(s.len);
    let p = s.cstr();
    var i = 0;
    while i < s.len {
        let c = p[i];
        if isAlpha(c) || isDigit(c) || c == 45 || c == 47 || c == 46 || c == 92 || c == 42 {
            ref b.writeByte(c);
        } else {
            ref b.writeByte(37);
            ref b.writeByte(hexDigit(int(c) >> 4));
            ref b.writeByte(hexDigit(int(c) & 15));
        }
        i += 1;
    }
    ref b.take()
}

// sessionAddress is the session bus's address: DBUS_SESSION_BUS_ADDRESS,
// else the socket "bus" in XDG_RUNTIME_DIR or /run/user/UID, where
// systemd's user session puts it.
fn sessionAddress() : str ! DbusError {
    let env = os.env("DBUS_SESSION_BUS_ADDRESS") ?? "";
    if env != "" { return env; }
    let xdg = os.env("XDG_RUNTIME_DIR") ?? "";
    if xdg != "" && fs.exists("{xdg}/bus") { return "unix:path={escapeAddressValue("{xdg}/bus")}"; }
    let run = "/run/user/{sysUid()}/bus";
    if fs.exists(run) { return "unix:path={run}"; }
    DbusError.Address("no session bus: DBUS_SESSION_BUS_ADDRESS is not set and {run} doesn't exist")
}

// systemAddress is the system bus's address: DBUS_SYSTEM_BUS_ADDRESS, else
// unix:path=/var/run/dbus/system_bus_socket.
fn systemAddress() : str {
    let env = os.env("DBUS_SYSTEM_BUS_ADDRESS") ?? "";
    env != "" ? env : "unix:path=/var/run/dbus/system_bus_socket"
}
