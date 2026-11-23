// updater on Linux: the AppImage the app runs from is replaced.

fn sysInstall(view Update u, view List<u8> bytes) : void ! UpdateError {
    let image = os.env("APPIMAGE") ?? "";
    if image.isEmpty() {
        return UpdateError.Unsupported("not running from an AppImage ($APPIMAGE is not set): a .deb or .rpm install is updated by the package manager");
    }
    if gzip.isGzip(bytes) {
        // Tauri v1's .AppImage.tar.gz
        let t = match tar.Reader.openGz(bytes, 4294967296) {
            Ok(t) => t,
            Err(e) => { return UpdateError.Install("unpacking the update: {e}"); },
        };
        for i, e in t.entries {
            if e.isFile() && e.name.endsWith(".AppImage") { return replaceImage(image, t.read(i)); }
        }
        return UpdateError.Install("the update's archive holds no .AppImage");
    }
    replaceImage(image, bytes)
}

// replaceImage writes the new image beside the old one, makes it
// executable and renames it over the old one (one step: the running
// image's file stays readable until it exits).
fn replaceImage(view str image, view List<u8> data) : void ! UpdateError {
    if !isElf(data) { return UpdateError.Install("the update is not an AppImage (no ELF header)"); }
    let tmp = "{image}.update-{os.pid()}";
    match fs.writeBytes(tmp, data) {
        Ok => {},
        Err(e) => {
            fs.remove(tmp).or({});
            return ioErr("writing the new AppImage beside {image}", e);
        },
    }
    match fs.chmod(tmp, 493) {     // 0755
        Ok => {},
        Err(e) => {
            fs.remove(tmp).or({});
            return ioErr("making it executable", e);
        },
    }
    match fs.rename(tmp, image) {
        Ok => {},
        Err(e) => {
            fs.remove(tmp).or({});
            return ioErr("replacing {image}", e);
        },
    }
}
