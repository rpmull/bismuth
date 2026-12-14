// dialog on Osmium OS.

fn sysPick(Mode mode, Options o) : List<str> ! DialogError {
    DialogError.Unavailable("native file dialog not available on Osmium")
}

fn sysMessage(str title, str text, Level level, int kind, webview.NativeHandle parent) : bool ! DialogError {
    eprint("{title}: {text}");
    false
}
