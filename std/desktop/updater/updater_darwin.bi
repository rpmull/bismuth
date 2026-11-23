// updater on macOS: the .app.tar.gz is unpacked beside the running
// bundle and swapped in.

fn sysInstall(view Update u, view List<u8> bytes) : void ! UpdateError {
    let app = bundleOf(os.exePath().or(""));
    if app.isEmpty() { return UpdateError.Unsupported("not running from an .app bundle"); }
    let parent = desktop.parentDir(app);
    let name = desktop.baseName(app);
    let stage = "{parent}/.{name}.update-{os.pid()}";
    fs.removeAll(stage).or({});
    match unpackApp(bytes, stage) {
        Ok => {},
        Err(e) => {
            fs.removeAll(stage).or({});
            return e;
        },
    }
    let old = "{parent}/.{name}.old-{os.pid()}";
    match fs.rename(app, old) {
        Ok => {},
        Err(e) => {
            fs.removeAll(stage).or({});
            return ioErr("moving {app} aside", e);
        },
    }
    match fs.rename(stage, app) {
        Ok => {},
        Err(e) => {
            fs.rename(old, app).or({});
            fs.removeAll(stage).or({});
            return ioErr("moving the new bundle to {app}", e);
        },
    }
    fs.removeAll(old).or({});
}

// bundleOf is the .app folder holding exe, or "".
fn bundleOf(view str exe) : str {
    var p = desktop.parentDir(exe);
    while p.len() > 1 {
        if p.endsWith(".app") { return p; }
        p = desktop.parentDir(p);
    }
    ""
}

// unpackApp unpacks a .app.tar.gz into dest, which becomes the bundle:
// the archive's first path part (Demo.app/) is dropped, as Tauri does.
fn unpackApp(view List<u8> bytes, view str dest) : void ! UpdateError {
    let t = match tar.Reader.openGz(bytes, 4294967296) {
        Ok(t) => t,
        Err(e) => { return UpdateError.Install("unpacking the update: {e}"); },
    };
    match fs.makeDirAll(dest) {
        Ok => {},
        Err(e) => { return ioErr("making {dest}", e); },
    }
    var files = 0;
    for i, e in t.entries {
        let clean = match archive.cleanPath(e.name) {
            Ok(p) => p,
            Err(err) => { return UpdateError.Install("the update holds a bad path {e.name:?}: {err}"); },
        };
        let slash = clean.find("/");
        if slash == null { continue; }    // the bundle folder itself
        let rel = clean.sub(slash + 1, clean.len());
        let path = "{dest}/{rel}";
        let mode = e.mode & 4095;
        match e.kind {
            Dir => {
                match fs.makeDirAll(path, mode == 0 ? 493 : mode | 448) {
                    Ok => {},
                    Err(err) => { return ioErr("making {path}", err); },
                }
            },
            File => {
                fs.makeDirAll(desktop.parentDir(path)).or({});
                match fs.writeBytes(path, t.read(i)) {
                    Ok => {},
                    Err(err) => { return ioErr("writing {path}", err); },
                }
                fs.chmod(path, mode == 0 ? 420 : mode).or({});
                files += 1;
            },
            Symlink => {
                if !linkStays(rel, e.linkName) { return UpdateError.Install("the update's link {e.name} points outside the bundle"); }
                fs.makeDirAll(desktop.parentDir(path)).or({});
                match fs.symlink(e.linkName, path) {
                    Ok => {},
                    Err(err) => { return ioErr("linking {path}", err); },
                }
            },
            _ => { return UpdateError.Install("the update holds {e.name}, which is neither a file, a folder nor a symbolic link"); },
        }
    }
    if files == 0 { return UpdateError.Install("the update's archive is empty"); }
    fs.chmod(dest, 493).or({});
}
