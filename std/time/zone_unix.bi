// Zones on Linux and macOS: the IANA database in /usr/share/zoneinfo, and
// /etc/localtime, a link to (or copy of) one of its files.

extern c fn readlink(*u8 path, *u8 buf, int size) : int;

fn sysZoneDirs() : List<str> {
    ["/usr/share/zoneinfo", "/usr/lib/zoneinfo", "/usr/share/lib/zoneinfo", "/etc/zoneinfo"]
}

fn sysLocalZone() : Zone {
    let name = localtimeName();
    loadZoneFile(name, "/etc/localtime").or(Zone.utc())
}

// localtimeName is the zone's name from the /etc/localtime link's target
// (.../zoneinfo/Europe/Paris), or "Local" for a plain file.
fn localtimeName() : str unsafe {
    var [512]u8 buf;
    let p = mem.cast<u8>(mem.addr(buf));
    let n = readlink("/etc/localtime".cstr(), p, 511);
    if n <= 0 { return "Local"; }
    let target = core.strFromBytes(p, n);
    let at = target.rfind("zoneinfo/");
    at != null ? target.sub(at + 9, target.len()) : "Local"
}
