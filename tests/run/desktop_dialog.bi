// std.desktop.dialog's parts that need no display: file:// URIs from the
// FileChooser portal turned into paths, filters as glob patterns and as
// the portal's a(sa(us)), the portal's options, and the zenity and
// kdialog command lines the Linux fallbacks run, attached to a parent's
// X11 window too (#495). A parent window is only type-checked here
// (showOver is never called: a dialog waits for a person);
// examples/desktop shows the dialogs themselves.
import std.desktop.dialog;
import std.os.dbus;
import std.webview;

// showOver puts every dialog over w; referenced, never called, so each
// OS's parent handling is compiled.
fn showOver(webview.Window w) : void ! dialog.DialogError {
    let files = dialog.openFile({ title: "Open", parent: w })?;
    let dirs = dialog.openFolder({ parent: w })?;
    let to = dialog.saveFile({ fileName: "a.txt", parent: w })?;
    dialog.message("Title", "{files} {dirs} {to ?? ""}", .Info, w)?;
    if dialog.confirm("Title", "text", .Warning, w)? { dialog.ask("Title", "text", .Error, w)?; }
    let h = w.nativeHandle();
    print("{h.kind} {h.xid}");
}

fn main() {
    // portal answers
    assert((dialog.uriToPath("file:///home/ann/a%20b.txt") ?? "") == "/home/ann/a b.txt", "a space");
    assert((dialog.uriToPath("file://localhost/tmp/x") ?? "") == "/tmp/x", "localhost");
    assert((dialog.uriToPath("file:///tmp/%C3%A9t%c3%a9") ?? "") == "/tmp/été", "UTF-8 escapes, either case");
    assert((dialog.uriToPath("file:///tmp/100%") ?? "") == "/tmp/100%", "a lone %");
    assert((dialog.uriToPath("file:///tmp/a%2Fb") ?? "") == "/tmp/a/b", "an escaped slash");
    assert(dialog.uriToPath("file://otherhost/tmp/x") == null, "another host");
    assert(dialog.uriToPath("https://example.com/x") == null, "not a file URI");
    assert(dialog.uriToPath("/tmp/x") == null, "a bare path");
    print("uriToPath: ok");

    // filters
    let List<dialog.Filter> filters = [
        dialog.Filter { name: "Images", extensions: ["png", ".jpg"] },
        dialog.Filter { name: "All files", extensions: ["*"] },
    ];
    print("patterns: {dialog.patterns(filters[0])} {dialog.patterns(filters[1])}");
    let pf = dialog.portalFilters(filters);
    print("portal filters {pf.sig()}: {pf.str()}");

    // portal options
    let open = dialog.portalOptions(dialog.Mode.OpenFile, { multiple: true, filters: filters, directory: "/tmp" });
    print("OpenFile options: {open.value().str()}");
    let folder = dialog.portalOptions(dialog.Mode.OpenFolder, { filters: filters });
    print("folder options: {folder.value().str()}");
    let save = dialog.portalOptions(dialog.Mode.SaveFile, { fileName: "notes.txt" });
    print("SaveFile options: {save.value().str()}");

    // helpers' command lines
    let o = dialog.Options { title: "Pick", directory: "/tmp", filters: filters, multiple: true };
    print("zenity open: {dialog.zenityArgs("zenity", dialog.Mode.OpenFile, o).join(" | ").replace("\n", "\\n")}");
    print("zenity folder: {dialog.zenityArgs("zenity", dialog.Mode.OpenFolder, { directory: "/srv/" }).join(" | ").replace("\n", "\\n")}");
    print("zenity save: {dialog.zenityArgs("zenity", dialog.Mode.SaveFile, { directory: "/tmp", fileName: "a.txt" }).join(" | ").replace("\n", "\\n")}");
    print("kdialog open: {dialog.kdialogArgs("kdialog", dialog.Mode.OpenFile, o).join(" | ").replace("\n", "\\n")}");
    print("kdialog save: {dialog.kdialogArgs("kdialog", dialog.Mode.SaveFile, { fileName: "a.txt" }).join(" | ")}");
    print("lines: {dialog.lines("/a b\n/c\n\n")}");

    // attached to a parent's X11 window
    print("portal parent: [{dialog.portalParent(0)}] [{dialog.portalParent(60817415)}]");
    print("zenity attached: {dialog.zenityArgs("zenity", dialog.Mode.OpenFile, { title: "Pick" }, 60817415).join(" | ").replace("\n", "\\n")}");
    print("kdialog attached: {dialog.kdialogArgs("kdialog", dialog.Mode.OpenFolder, {}, 60817415).join(" | ")}");
    print("zenity message attached: {dialog.zenityMessage("zenity", "T", "text", dialog.Level.Warning, 1, 60817415).join(" | ")}");
    print("kdialog message attached: {dialog.kdialogMessage("kdialog", "T", "text", dialog.Level.Info, 2, 60817415).join(" | ")}");
    print("zenity message: {dialog.zenityMessage("zenity", "", "text", dialog.Level.Info, 0).join(" | ")}");
    let fn(webview.Window) : void ! dialog.DialogError over = showOver;
    let dialog.Options none = {};
    print("no parent by default: {none.parent == null}");
}
