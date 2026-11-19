package install

import (
	"fmt"
	"os/exec"
	"path/filepath"
)

// On Linux, .bi files get a shared-mime-info type: text/x-bismuth, glob
// *.bi, a sub-class of text/plain (so text editors offer to open them),
// with an icon in the hicolor theme. update-mime-database rebuilds the
// cache that file managers read.

const mimeType = "text/x-bismuth"

const mimeXML = `<?xml version="1.0" encoding="UTF-8"?>
<!-- Written by "bic install"; "bic uninstall" removes it. -->
<mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
  <mime-type type="text/x-bismuth">
    <comment>Bismuth source code</comment>
    <sub-class-of type="text/plain"/>
    <generic-icon name="text-x-generic"/>
    <icon name="text-x-bismuth"/>
    <glob pattern="*.bi"/>
  </mime-type>
</mime-info>
`

func (l *Layout) mimeDir() string     { return filepath.Join(l.Data, "mime") }
func (l *Layout) mimePackage() string { return filepath.Join(l.mimeDir(), "packages", "bismuth.xml") }
func (l *Layout) mimeIcon() string {
	return filepath.Join(l.Data, "icons", "hicolor", "scalable", "mimetypes", "text-x-bismuth.svg")
}

func registerMime(o *Options, l *Layout) error {
	changed, err := writeFileAtomic(l.mimePackage(), []byte(mimeXML), 0o644)
	if err != nil {
		return err
	}
	ic, err := writeFileAtomic(l.mimeIcon(), iconSVG, 0o644)
	if err != nil {
		return err
	}
	if !changed && !ic {
		fmt.Fprintf(o.Out, ".bi files are already registered (%s)\n", mimeType)
		return nil
	}
	fmt.Fprintf(o.Out, "registered .bi files as %s in %s\n", mimeType, l.tilde(l.mimePackage()))
	updateMimeDatabase(o, l)
	return nil
}

func unregisterMime(o *Options, l *Layout) error {
	gone, err := removeFile(l.mimePackage())
	if err != nil {
		return err
	}
	ic, err := removeFile(l.mimeIcon())
	if err != nil {
		return err
	}
	if gone || ic {
		fmt.Fprintf(o.Out, "unregistered .bi files (%s)\n", mimeType)
		updateMimeDatabase(o, l)
		removeEmptyDir(filepath.Dir(l.mimePackage()))
	}
	return nil
}

// updateMimeDatabase rebuilds the mime cache. Without shared-mime-info
// the package file is still picked up once it is installed.
func updateMimeDatabase(o *Options, l *Layout) {
	tool, err := exec.LookPath("update-mime-database")
	if err != nil {
		fmt.Fprintln(o.Out, "note: update-mime-database (shared-mime-info) is not installed; file managers pick up .bi files once it is")
		return
	}
	if out, err := exec.Command(tool, l.mimeDir()).CombinedOutput(); err != nil {
		fmt.Fprintf(o.Out, "warning: update-mime-database %s: %v\n%s", l.mimeDir(), err, out)
	}
}
