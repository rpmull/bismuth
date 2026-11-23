// opener on Linux: xdg-open (else gio open), and the FileManager1 D-Bus
// interface for reveal.

import std.io.fs;
import std.os;
import std.os.dbus;

fn sysOpen(str target, bool isPath) : void ! OpenError {
    let xdg = desktop.findProgram("xdg-open");
    if xdg != null { return launch([xdg, target]); }
    let gio = desktop.findProgram("gio");
    if gio != null { return launch([gio, "open", target]); }
    OpenError.Failed("neither xdg-open nor gio is installed")
}

fn sysReveal(str path) : void ! OpenError {
    if showItems(path) { return; }
    let dir = fs.isDirPath(path) ? path : desktop.parentDir(path);
    sysOpen(dir, true)
}

// showItems asks the session's file manager to show path selected.
fn showItems(view str path) : bool {
    let r = await showItemsAsync(fileUri(path));
    r.isOk()
}

async fn showItemsAsync(str uri) : void ! dbus.DbusError {
    let bus = await dbus.session()?;
    await bus.callMethod("org.freedesktop.FileManager1", "/org/freedesktop/FileManager1", "org.freedesktop.FileManager1",
        "ShowItems", [dbus.strs([uri]), dbus.Value.Str("")])?;
}

// fileUri is a file:// URI for an absolute path, percent-encoding what a
// URI path can't hold.
fn fileUri(view str path) : str {
    var b = StrBuf.new();
    ref b.write("file://");
    for i in 0..path.len() {
        let c = path.byteAt(i);
        let plain = (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c == 47 || c == 45 || c == 46 || c == 95 || c == 126;
        if plain { ref b.writeByte(c); } else { ref b.write("%{int(c):02X}"); }
    }
    ref b.take()
}
