// dialog on OSMX.

fn sysPick(Mode mode, Options o) : List<str> ! DialogError {
    DialogError.Unavailable("native file dialog not available on OSMX")
}

fn sysMessage(str title, str text, Level level, int kind, webview.NativeHandle parent) : bool ! DialogError {
    eprint("{title}: {text}");
    false
}
