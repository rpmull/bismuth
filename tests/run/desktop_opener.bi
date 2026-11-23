// std.desktop.opener's URL check (nothing is opened): the schemes allowed
// by default (http, https, mailto), others only when named, and URLs
// with spaces, quotes or control characters, or an http URL without a
// host, refused. openPath and reveal refuse a path that does not exist.
import std.desktop.opener;

fn main() {
    let List<str> defaults = ["http", "https", "mailto"];
    let cases = [
        ("https://example.com/a?b=c#d", true),
        ("HTTP://Example.com", true),
        ("http://127.0.0.1:8080/", true),
        ("mailto:someone@example.com", true),
        ("file:///etc/passwd", false),
        ("javascript:alert(1)", false),
        ("ms-settings:privacy", false),
        ("ssh://host", false),
        ("/usr/bin/xterm", false),
        ("C:\\Windows\\notepad.exe", false),
        ("-e evil", false),
        ("https://example.com/a b", false),
        ("https://example.com/\"x", false),
        ("https://example.com/\nx", false),
        ("https:example.com", false),
        ("http:///path", false),
        ("https://", false),
        ("", false),
        ("1http://x", false),
    ];
    for c in cases {
        let got = opener.urlAllowed(c.0, defaults);
        assert(got == c.1, "urlAllowed({c.0:?}) is {got}");
    }
    print("default schemes: {cases.len} cases");

    let List<str> withSsh = ["https", "SSH"];
    assert(opener.urlAllowed("ssh://host", withSsh), "ssh when named");
    assert(!opener.urlAllowed("http://example.com", withSsh), "http when not named");
    print("named schemes: ssh allowed, http not");

    print("schemes: {opener.schemeOf("HTTPS://x") ?? "-"} {opener.schemeOf("mailto:a@b") ?? "-"} {opener.schemeOf("git+ssh://h") ?? "-"} {opener.schemeOf("no scheme") ?? "-"} {opener.schemeOf(":x") ?? "-"}");

    match opener.openUrl("file:///etc/passwd") {
        Ok => panic("a file: URL was opened"),
        Err(e) => print("openUrl(file:...): {e}"),
    }
    match opener.openPath("desktop_opener.does-not-exist") {
        Ok => panic("a missing path was opened"),
        Err(e) => print("openPath(missing): {e}"),
    }
    match opener.reveal("") {
        Ok => panic("an empty path was revealed"),
        Err(e) => print("reveal(\"\"): {e}"),
    }
}
