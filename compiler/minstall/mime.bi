// mime: the .bi file type on Linux (a port of install/mime.go).
//
// On Linux, .bi files get a shared-mime-info type: text/x-bismuth, glob
// *.bi, a sub-class of text/plain (so text editors offer to open them),
// with an icon in the hicolor theme. update-mime-database rebuilds the
// cache that file managers read.

import minstall.layout;
import minstall.files;
import minstall.osys;
import minstall.fpath;
import minstall.assets;

const MIME_TYPE = "text/x-bismuth";

fn mimeXML() : str {
    var b = StrBuf.new();
    ref b.write("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
    ref b.write("<!-- Written by \"bic install\"; \"bic uninstall\" removes it. -->\n");
    ref b.write("<mime-info xmlns=\"http://www.freedesktop.org/standards/shared-mime-info\">\n");
    ref b.write("  <mime-type type=\"text/x-bismuth\">\n");
    ref b.write("    <comment>Bismuth source code</comment>\n");
    ref b.write("    <sub-class-of type=\"text/plain\"/>\n");
    ref b.write("    <generic-icon name=\"text-x-generic\"/>\n");
    ref b.write("    <icon name=\"text-x-bismuth\"/>\n");
    ref b.write("    <glob pattern=\"*.bi\"/>\n");
    ref b.write("  </mime-type>\n");
    ref b.write("</mime-info>\n");
    b.str()
}

fn mimeDir(view layout.Layout l) : str { fpath.join(l.data, "mime") }

fn mimePackage(view layout.Layout l) : str { fpath.join3(mimeDir(l), "packages", "bismuth.xml") }

fn mimeIcon(view layout.Layout l) : str {
    var ps = List<str>();
    ref ps.push(l.data);
    ref ps.push("icons");
    ref ps.push("hicolor");
    ref ps.push("scalable");
    ref ps.push("mimetypes");
    ref ps.push("text-x-bismuth.svg");
    fpath.joinList(ps)
}

fn registerMime(ref layout.Options o, view layout.Layout l) : str {
    var err = "";
    let changed = files.writeFileAtomic(mimePackage(l), mimeXML(), 420, ref err);
    if err != "" { return err; }
    let ic = files.writeFileAtomic(mimeIcon(l), assets.iconSVG(), 420, ref err);
    if err != "" { return err; }
    if !changed && !ic {
        layout.say(ref o, ".bi files are already registered ({MIME_TYPE})\n");
        return "";
    }
    layout.say(ref o, "registered .bi files as {MIME_TYPE} in {layout.tilde(l, mimePackage(l))}\n");
    updateMimeDatabase(ref o, l);
    ""
}

fn unregisterMime(ref layout.Options o, view layout.Layout l) : str {
    var err = "";
    let gone = files.removeFile(mimePackage(l), ref err);
    if err != "" { return err; }
    let ic = files.removeFile(mimeIcon(l), ref err);
    if err != "" { return err; }
    if gone || ic {
        layout.say(ref o, "unregistered .bi files ({MIME_TYPE})\n");
        updateMimeDatabase(ref o, l);
        files.removeEmptyDir(fpath.dir(mimePackage(l)));
    }
    ""
}

// updateMimeDatabase rebuilds the mime cache. Without shared-mime-info
// the package file is still picked up once it is installed.
fn updateMimeDatabase(ref layout.Options o, view layout.Layout l) {
    var err = "";
    let tool = osys.lookPath("update-mime-database", ref err);
    if err != "" {
        layout.say(ref o, "note: update-mime-database (shared-mime-info) is not installed; file managers pick up .bi files once it is\n");
        return;
    }
    var argv = List<str>();
    ref argv.push(tool);
    ref argv.push(mimeDir(l));
    var out = "";
    let re = osys.runCombined(argv, ref out);
    if re != "" { layout.say(ref o, "warning: update-mime-database {mimeDir(l)}: {re}\n{out}"); }
}
