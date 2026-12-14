// updater on OSMX: OS-level updates are handled by osupdate.

fn sysInstall(view Update u, view List<u8> bytes) : void ! UpdateError {
    UpdateError.Unsupported("use osupdate on OSMX")
}
