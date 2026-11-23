// updater on Windows: the NSIS or MSI installer is written to %TEMP% and
// started; the process then exits.

import std.os.windows;

@link("shell32") extern c fn ShellExecuteW(int hwnd, *u16 verb, *u16 file, *u16 params, *u16 dir, i32 show) : int;

const SW_SHOW = 5;

enum Kind { Nsis, Msi }

fn kindOf(view List<u8> b) : Kind? {
    if b.len() > 2 && b[0] == 77 && b[1] == 90 { return Kind.Nsis; }       // MZ
    if b.len() > 8 && b[0] == 208 && b[1] == 207 && b[2] == 17 && b[3] == 224 && b[4] == 161 && b[5] == 177 && b[6] == 26 && b[7] == 225 { return Kind.Msi; }  // OLE compound file
    null
}

fn sysInstall(view Update u, view List<u8> bytes) : void ! UpdateError {
    var data = bytes.clone();
    if zip.isZip(bytes) {
        // Tauri v1's .nsis.zip and .msi.zip
        let z = match zip.Reader.open(bytes.clone()) {
            Ok(z) => z,
            Err(e) => { return UpdateError.Install("unpacking the update: {e}"); },
        };
        var found = false;
        for i, e in z.entries {
            let n = e.name.toLower();
            if e.isFile() && (n.endsWith(".exe") || n.endsWith(".msi")) {
                data = match z.read(i, u.config.maxBytes) {
                    Ok(d) => d,
                    Err(err) => { return UpdateError.Install("unpacking {e.name}: {err}"); },
                };
                found = true;
                break;
            }
        }
        if !found { return UpdateError.Install("the update's zip holds no .exe or .msi"); }
    }
    let kind = kindOf(data);
    if kind == null { return UpdateError.Install("the update is neither an NSIS installer (.exe) nor an .msi"); }
    let temp = os.env("TEMP") ?? os.env("TMP") ?? "C:\\Windows\\Temp";
    let exe = os.exePath().or("");
    var stem = desktop.baseName(exe);
    if stem.toLower().endsWith(".exe") { stem = stem.sub(0, stem.len() - 4); }
    let dir = "{temp}\\{stem}-{u.version}-updater-{os.pid()}";
    match fs.makeDirAll(dir) {
        Ok => {},
        Err(e) => { return ioErr("making {dir}", e); },
    }
    let file = "{dir}\\{stem}-{u.version}-installer{kind == Kind.Msi ? ".msi" : ".exe"}";
    match fs.writeBytes(file, data) {
        Ok => {},
        Err(e) => { return ioErr("writing {file}", e); },
    }
    let args = os.args();
    var rest = List<str>();
    for i in 1..args.len() { ref rest.push(args[i]); }
    let mode = u.config.installMode;
    var program = file;
    var params = List<str>();
    if kind == Kind.Nsis {
        params = nsisArgs(mode, rest);
    } else {
        program = "{os.env("SystemRoot") ?? "C:\\Windows"}\\System32\\msiexec.exe";
        params = msiArgs(mode, file, rest);
    }
    unsafe {
        let verb = windows.wide("open");
        let p = windows.wide(program);
        let a = windows.wide(params.join(" "));
        let r = ShellExecuteW(0, verb.asSlice().data(), p.asSlice().data(), a.asSlice().data(), mem.null<u16>(), i32(SW_SHOW));
        if r <= 32 { return UpdateError.Install("starting {program}: ShellExecuteW error {r}"); }
    }
    let f = u.config.beforeExit;
    f();
    os.exit(0)
}
