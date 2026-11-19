package main

// App packaging: Windows resources (manifest, icon, version information)
// and macOS .app bundles. See "GUI programs: icons, manifests and app
// bundles" in docs/tooling.md.

import (
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"

	"git.philab.io/ryan/bismuth/compiler/icon"
	"git.philab.io/ryan/bismuth/compiler/macho"
	"git.philab.io/ryan/bismuth/compiler/pe"
)

// appFlags are the packaging flags.
type appFlags struct {
	app                          *bool
	icon, name, id, version      *string
	company, copyright, manifest *string
	signIdentity                 *string
	decoded                      *icon.Icon // --icon, once read
}

func addAppFlags(fs *flag.FlagSet) *appFlags {
	return &appFlags{
		app:          fs.Bool("app", false, "macOS: write a .app bundle; Windows: the same as --gui"),
		icon:         fs.String("icon", "", "the program's icon: a PNG (1024x1024 is best) or .ico file"),
		name:         fs.String("app-name", "", "the program's name in version information and Info.plist"),
		id:           fs.String("app-id", "", "macOS bundle identifier (com.example.app)"),
		version:      fs.String("app-version", "", "the program's version, such as 1.2.3"),
		company:      fs.String("company", "", "Windows: CompanyName in version information"),
		copyright:    fs.String("copyright", "", "copyright notice in version information and Info.plist"),
		manifest:     fs.String("manifest", "", "Windows: an application manifest to embed instead of the default"),
		signIdentity: fs.String("sign-identity", "", "macOS: sign with this identity through codesign (on a Mac)"),
	}
}

// metadata reports whether any flag that sets version information is given.
func (a *appFlags) metadata() bool {
	return *a.name != "" || *a.version != "" || *a.company != "" || *a.copyright != ""
}

// check rejects flags that do nothing for the command and target.
func (a *appFlags) check(cmd, target string) error {
	if *a.app && cmd != "build" {
		return fmt.Errorf("--app is for bic build")
	}
	if *a.version != "" {
		if _, err := pe.ParseVersion(*a.version); err != nil {
			return fmt.Errorf("--app-version: %v", err)
		}
	}
	described := *a.icon != "" || a.metadata() || *a.id != ""
	switch target {
	case "linux":
		if *a.app || described || *a.manifest != "" || *a.signIdentity != "" {
			return fmt.Errorf("--app, --icon, --app-* and the other packaging flags are for Windows and macOS targets")
		}
	case "windows":
		if *a.signIdentity != "" {
			return fmt.Errorf("--sign-identity signs macOS builds; sign a Windows executable with signtool")
		}
	case "darwin":
		if *a.manifest != "" {
			return fmt.Errorf("--manifest is for Windows executables")
		}
		if described && !*a.app {
			return fmt.Errorf("--icon and --app-* describe an app bundle on macOS: add --app")
		}
		if *a.signIdentity != "" && runtime.GOOS != "darwin" {
			return fmt.Errorf("--sign-identity runs codesign, which needs a Mac; build here and sign there (docs/tooling.md)")
		}
	}
	if *a.icon != "" { // read it now, not after compiling
		if _, err := a.loadIcon(); err != nil {
			return err
		}
	}
	return nil
}

func (a *appFlags) versionString() string {
	if *a.version != "" {
		return *a.version
	}
	return "1.0"
}

// loadIcon reads --icon (once).
func (a *appFlags) loadIcon() (*icon.Icon, error) {
	if a.decoded != nil {
		return a.decoded, nil
	}
	data, err := os.ReadFile(*a.icon)
	if err != nil {
		return nil, fmt.Errorf("--icon: %v", err)
	}
	ic, err := icon.Decode(data)
	if err != nil {
		return nil, fmt.Errorf("--icon %s: %v", *a.icon, err)
	}
	a.decoded = ic
	return ic, nil
}

// winResources are the resources of a Windows executable written to exe:
// the manifest (the default when nil comes back), the icon, and version
// information for a GUI program or when a flag sets some.
func (a *appFlags) winResources(exe string, gui bool) (*pe.Resources, error) {
	res := &pe.Resources{}
	if *a.manifest != "" {
		m, err := os.ReadFile(*a.manifest)
		if err != nil {
			return nil, err
		}
		res.Manifest = string(m)
	}
	if *a.icon != "" {
		ic, err := a.loadIcon()
		if err != nil {
			return nil, err
		}
		if res.Icons, err = pe.ParseICO(ic.ICO()); err != nil {
			return nil, fmt.Errorf("%s: %v", *a.icon, err)
		}
	}
	if gui || a.metadata() {
		base := filepath.Base(exe)
		name := *a.name
		if name == "" {
			name = strings.TrimSuffix(base, filepath.Ext(base))
		}
		ver := a.versionString()
		v, _ := pe.ParseVersion(ver) // checked by check
		vi := &pe.VersionInfo{FileVersion: v, ProductVersion: v}
		add := func(k, v string) {
			if v != "" {
				vi.Strings = append(vi.Strings, [2]string{k, v})
			}
		}
		add("CompanyName", *a.company)
		add("FileDescription", name)
		add("FileVersion", ver)
		add("InternalName", name)
		add("LegalCopyright", *a.copyright)
		add("OriginalFilename", base)
		add("ProductName", name)
		add("ProductVersion", ver)
		res.Version = vi
	}
	return res, nil
}

// bundlePath is where --app writes the bundle: -o, with .app added when
// it lacks it, else the program's name plus .app.
func (a *appFlags) bundlePath(out, file string) string {
	if out != "" {
		if !strings.HasSuffix(out, ".app") {
			out += ".app"
		}
		return out
	}
	name := *a.name
	if name == "" {
		name = strings.TrimSuffix(filepath.Base(file), ".bi")
	}
	return name + ".app"
}

// bundle describes the bundle at path.
func (a *appFlags) bundle(path string) (*macho.Bundle, error) {
	name := *a.name
	if name == "" {
		name = strings.TrimSuffix(filepath.Base(path), ".app")
	}
	id := *a.id
	if id == "" {
		id = "local.bismuth." + bundleIDPart(name)
	}
	for _, c := range id {
		if !(c == '.' || c == '-' || c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
			return nil, fmt.Errorf("--app-id %q: use letters, digits, '-' and '.' (com.example.app)", id)
		}
	}
	b := &macho.Bundle{Name: name, Executable: name, ID: id, Version: a.versionString(), Copyright: *a.copyright}
	if *a.icon != "" {
		ic, err := a.loadIcon()
		if err != nil {
			return nil, err
		}
		b.Icon = ic.ICNS()
	}
	return b, nil
}

// bundleIDPart makes a name usable in a bundle identifier.
func bundleIDPart(s string) string {
	var b strings.Builder
	for _, c := range strings.ToLower(s) {
		if c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' {
			b.WriteRune(c)
		} else {
			b.WriteByte('-')
		}
	}
	if b.Len() == 0 {
		return "app"
	}
	return b.String()
}

// writeBundle writes the .app bundle at path around img, an executable as
// the macOS linker wrote it. A bundle already at path is replaced.
func writeBundle(img []byte, path string, b *macho.Bundle) error {
	if fi, err := os.Stat(path); err == nil {
		if _, err := os.Stat(filepath.Join(path, "Contents", "Info.plist")); !fi.IsDir() || err != nil {
			return fmt.Errorf("%s exists and is not an app bundle", path)
		}
		if err := os.RemoveAll(path); err != nil {
			return err
		}
	}
	files, err := b.Files(img)
	if err != nil {
		return err
	}
	for p, data := range files {
		full := filepath.Join(path, filepath.FromSlash(p))
		if err := os.MkdirAll(filepath.Dir(full), 0755); err != nil {
			return err
		}
		mode := os.FileMode(0644)
		if strings.HasPrefix(p, "Contents/MacOS/") {
			mode = 0755
		}
		if err := os.WriteFile(full, data, mode); err != nil {
			return err
		}
	}
	return nil
}

// codesign signs path (a bundle or an executable) with a Developer ID
// identity and the hardened runtime, which notarization requires.
func codesign(path, identity string) error {
	c := exec.Command("codesign", "--force", "--timestamp", "--options", "runtime", "--sign", identity, path)
	c.Stdout, c.Stderr = os.Stdout, os.Stderr
	if err := c.Run(); err != nil {
		return fmt.Errorf("codesign: %v", err)
	}
	return nil
}
