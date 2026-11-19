package install

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

// env is a fake environment for Options.Getenv.
type env map[string]string

func (e env) get(k string) string { return e[k] }

// fakeTools writes stand-ins for bic and bils into a new directory and
// returns bic's path.
func fakeTools(t *testing.T, goos, content string, withBils bool) string {
	t.Helper()
	dir := t.TempDir()
	exe := func(n string) string {
		if goos == "windows" {
			return n + ".exe"
		}
		return n
	}
	bic := filepath.Join(dir, exe("bic"))
	if err := os.WriteFile(bic, []byte("bic "+content), 0o755); err != nil {
		t.Fatal(err)
	}
	if withBils {
		if err := os.WriteFile(filepath.Join(dir, exe("bils")), []byte("bils "+content), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	return bic
}

func read(t *testing.T, p string) string {
	t.Helper()
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func count(s, sub string) int { return strings.Count(s, sub) }

func unixOpts(t *testing.T, home, src, ver string, e env) Options {
	var out bytes.Buffer
	if e["PATH"] == "" {
		e["PATH"] = "/usr/bin:/bin"
	}
	return Options{Home: home, Source: src, Version: ver, Getenv: e.get, Out: &out, GOOS: "linux"}
}

func skipWindows(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Unix layout")
	}
}

func TestUnixInstallReinstallUninstall(t *testing.T) {
	skipWindows(t)
	home := t.TempDir()
	os.WriteFile(filepath.Join(home, ".bashrc"), []byte("alias ll='ls -l'"), 0o644) // no final newline
	e := env{"SHELL": "/usr/bin/zsh"}
	src := fakeTools(t, "linux", "1", true)
	o := unixOpts(t, home, src, "0.1.1", e)
	for i := 0; i < 3; i++ {
		if err := Install(o); err != nil {
			t.Fatal(err)
		}
	}
	bin := filepath.Join(home, ".local", "bin")
	if got := read(t, filepath.Join(bin, "bic")); got != "bic 1" {
		t.Fatalf("bic = %q", got)
	}
	if got := read(t, filepath.Join(bin, "bils")); got != "bils 1" {
		t.Fatalf("bils = %q", got)
	}
	line := `. "$HOME/.local/share/bismuth/env"`
	for _, f := range []string{".profile", ".bashrc", ".zshenv"} {
		if n := count(read(t, filepath.Join(home, f)), line); n != 1 {
			t.Errorf("%s sources the env script %d times, want once", f, n)
		}
	}
	if !strings.HasPrefix(read(t, filepath.Join(home, ".bashrc")), "alias ll='ls -l'\n") {
		t.Errorf(".bashrc lost its contents: %q", read(t, filepath.Join(home, ".bashrc")))
	}
	if s := read(t, filepath.Join(home, ".local/share/bismuth/env")); !strings.Contains(s, `export PATH="$HOME/.local/bin:$PATH"`) {
		t.Errorf("env script:\n%s", s)
	}
	xml := read(t, filepath.Join(home, ".local/share/mime/packages/bismuth.xml"))
	for _, want := range []string{`type="text/x-bismuth"`, `<glob pattern="*.bi"/>`, `<sub-class-of type="text/plain"/>`} {
		if !strings.Contains(xml, want) {
			t.Errorf("mime package lacks %s", want)
		}
	}
	l, _ := Resolve(o)
	if m := l.ReadManifest(); m == nil || m.Version != "0.1.1" || len(m.Tools) != 2 {
		t.Errorf("manifest = %+v", m)
	}

	// a newer bic updates in place
	o.Source = fakeTools(t, "linux", "2", true)
	o.Version = "0.1.2"
	out := o.Out.(*bytes.Buffer)
	out.Reset()
	if err := Install(o); err != nil {
		t.Fatal(err)
	}
	if got := read(t, filepath.Join(bin, "bic")); got != "bic 2" {
		t.Fatalf("after update bic = %q", got)
	}
	if !strings.Contains(out.String(), "updated bic (0.1.1 → 0.1.2)") {
		t.Errorf("update report:\n%s", out)
	}
	if n := count(read(t, filepath.Join(home, ".profile")), line); n != 1 {
		t.Errorf(".profile sources the env script %d times after update", n)
	}
	ents, _ := os.ReadDir(bin)
	if len(ents) != 2 {
		t.Errorf("bin holds %d files, want bic and bils", len(ents))
	}

	if err := Uninstall(o); err != nil {
		t.Fatal(err)
	}
	for _, p := range []string{"bin/bic", "bin/bils", "share/bismuth", "share/mime/packages/bismuth.xml",
		"share/icons/hicolor/scalable/mimetypes/text-x-bismuth.svg"} {
		if _, err := os.Stat(filepath.Join(home, ".local", p)); err == nil {
			t.Errorf("~/.local/%s is still there", p)
		}
	}
	if got := read(t, filepath.Join(home, ".bashrc")); got != "alias ll='ls -l'\n" {
		t.Errorf(".bashrc after uninstall = %q", got)
	}
	for _, f := range []string{".profile", ".zshenv"} { // created by install, nothing else in them
		if _, err := os.Stat(filepath.Join(home, f)); err == nil {
			t.Errorf("~/%s is still there", f)
		}
	}
	if _, err := os.Stat(bin); err != nil {
		t.Errorf("~/.local/bin is shared and must stay: %v", err)
	}
}

func TestUnixAlreadyOnPath(t *testing.T) {
	skipWindows(t)
	home := t.TempDir()
	bin := filepath.Join(home, ".local", "bin")
	o := unixOpts(t, home, fakeTools(t, "linux", "1", false), "0.1.1", env{"PATH": "/usr/bin:" + bin + "/"})
	if err := Install(o); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(home, ".profile")); err == nil {
		t.Error("~/.profile written although the bin directory is on PATH")
	}
	if !strings.Contains(o.Out.(*bytes.Buffer).String(), "already on PATH") {
		t.Errorf("report:\n%s", o.Out)
	}
}

func TestUnixFishAndPrefix(t *testing.T) {
	skipWindows(t)
	home := t.TempDir()
	prefix := t.TempDir()
	o := unixOpts(t, home, fakeTools(t, "linux", "1", true), "0.1.1", env{"SHELL": "/usr/bin/fish"})
	o.Prefix = prefix
	o.NoRegister = true
	for i := 0; i < 2; i++ {
		if err := Install(o); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := os.Stat(filepath.Join(prefix, "bin", "bils")); err != nil {
		t.Fatal(err)
	}
	fish := read(t, filepath.Join(home, ".config/fish/conf.d/bismuth.fish"))
	if !strings.Contains(fish, "'"+filepath.Join(prefix, "bin")+"'") {
		t.Errorf("fish file:\n%s", fish)
	}
	if n := count(read(t, filepath.Join(home, ".profile")), filepath.Join(prefix, "share/bismuth/env")); n != 1 {
		t.Errorf(".profile sources the prefix's env script %d times", n)
	}
	if _, err := os.Stat(filepath.Join(prefix, "share/mime")); err == nil {
		t.Error("--no-register wrote a mime type")
	}
	if err := Uninstall(o); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(home, ".config/fish/conf.d/bismuth.fish")); err == nil {
		t.Error("fish file left behind")
	}
}

func TestPlaceFileMovesRunningAside(t *testing.T) {
	// the Windows path: the old file is renamed aside before the new one
	// takes its name (here on whatever OS runs the test)
	dir := t.TempDir()
	dst := filepath.Join(dir, "bic.exe")
	os.WriteFile(dst, []byte("old"), 0o755)
	os.WriteFile(dst+".old", []byte("older"), 0o755) // left by an earlier update
	src := filepath.Join(t.TempDir(), "bic.exe")
	os.WriteFile(src, []byte("new"), 0o755)
	what, err := placeFile(src, dst, "windows")
	if err != nil || what != placedUpdated {
		t.Fatalf("placeFile = %v, %v", what, err)
	}
	if got := read(t, dst); got != "new" {
		t.Fatalf("dst = %q", got)
	}
	cleanAside(dir)
	ents, _ := os.ReadDir(dir)
	if len(ents) != 1 {
		t.Errorf("left %d files, want only bic.exe", len(ents))
	}
	if what, _ := placeFile(src, dst, "windows"); what != placedUnchanged {
		t.Errorf("same bytes again: %v, want unchanged", what)
	}
	if what, _ := placeFile(dst, dst, "windows"); what != placedSelf {
		t.Errorf("installing itself: %v, want self", what)
	}
}

func winOpts(t *testing.T, reg *MemRegistry, src string) Options {
	local := t.TempDir()
	e := env{"LOCALAPPDATA": local, "SystemRoot": `C:\Windows`}
	var out bytes.Buffer
	return Options{GOOS: "windows", Home: t.TempDir(), Getenv: e.get, Registry: reg, Source: src, Version: "0.1.1", Out: &out}
}

func TestWindowsInstallReinstallUninstall(t *testing.T) {
	reg := NewMemRegistry()
	o := winOpts(t, reg, fakeTools(t, "windows", "1", true))
	o.Getenv = env{"LOCALAPPDATA": o.Getenv("LOCALAPPDATA"), "USERPROFILE": `C:\Users\u`}.get
	before := `C:\Windows;%USERPROFILE%\go\bin;`
	reg.SetString("Environment", "Path", before, true)
	reg.SetString(`Software\Classes\.bi\OpenWithProgids`, "Editor.bi", "", false)
	for i := 0; i < 3; i++ {
		if err := Install(o); err != nil {
			t.Fatal(err)
		}
	}
	l, _ := Resolve(o)
	if want := filepath.Join(o.Getenv("LOCALAPPDATA"), "Programs", "Bismuth", "bin"); l.Bin != want {
		t.Fatalf("bin = %s, want %s", l.Bin, want)
	}
	for _, f := range []string{"bic.exe", "bils.exe"} {
		if _, err := os.Stat(filepath.Join(l.Bin, f)); err != nil {
			t.Fatal(err)
		}
	}
	path, expand, _ := reg.GetString("Environment", "Path")
	if !expand {
		t.Error("Path lost its REG_EXPAND_SZ type")
	}
	if path != `C:\Windows;%USERPROFILE%\go\bin;`+l.Bin {
		t.Errorf("Path = %q", path)
	}
	assoc, _, _ := reg.GetString(`Software\Classes\.bi`, "")
	if assoc != progID {
		t.Errorf(".bi = %q", assoc)
	}
	for _, kv := range [][3]string{
		{`Software\Classes\.bi`, "PerceivedType", "text"},
		{`Software\Classes\.bi`, "Content Type", "text/x-bismuth"},
		{`Software\Classes\Bismuth.Source\DefaultIcon`, "", filepath.Join(l.Root, "bismuth.ico")},
		{`Software\Classes\Bismuth.Source\shell\open\command`, "", `"%SystemRoot%\System32\notepad.exe" "%1"`},
		{`Software\Classes\Bismuth.Source\shell\run\command`, "", `"%ComSpec%" /k ""` + filepath.Join(l.Bin, "bic.exe") + `" run "%1""`},
	} {
		if got, _, err := reg.GetString(kv[0], kv[1]); err != nil || got != kv[2] {
			t.Errorf("%s\\%s = %q, %v; want %q", kv[0], kv[1], got, err, kv[2])
		}
	}
	if _, err := os.Stat(filepath.Join(l.Root, "bismuth.ico")); err != nil {
		t.Error(err)
	}

	// a Path entry written another way (%LOCALAPPDATA%, trailing slash) is
	// the same entry
	reg.SetString("Environment", "Path", `C:\Windows;%LOCALAPPDATA%\Programs\Bismuth\bin\`, true)
	if err := Install(o); err != nil {
		t.Fatal(err)
	}
	if p, _, _ := reg.GetString("Environment", "Path"); p != `C:\Windows;%LOCALAPPDATA%\Programs\Bismuth\bin\` {
		t.Errorf("Path = %q, want it unchanged", p)
	}

	if err := Uninstall(o); err != nil {
		t.Fatal(err)
	}
	if p, _, _ := reg.GetString("Environment", "Path"); p != `C:\Windows` {
		t.Errorf("Path after uninstall = %q", p)
	}
	if ks := reg.Keys(`Software\Classes\Bismuth.Source`); len(ks) != 0 {
		t.Errorf("left %v", ks)
	}
	if _, _, err := reg.GetString(`Software\Classes\.bi\OpenWithProgids`, "Editor.bi"); err != nil {
		t.Error("an editor's OpenWithProgids entry was removed")
	}
	if _, _, err := reg.GetString(`Software\Classes\.bi`, ""); err == nil {
		t.Error(".bi default left behind")
	}
	if _, err := os.Stat(l.Root); err == nil {
		t.Errorf("%s left behind", l.Root)
	}
}

func TestWindowsKeepsOtherDefault(t *testing.T) {
	reg := NewMemRegistry()
	o := winOpts(t, reg, fakeTools(t, "windows", "1", false))
	o.NoModifyPath = true
	reg.SetString(`Software\Classes\.bi`, "", "VSCode.bi", false)
	if err := Install(o); err != nil {
		t.Fatal(err)
	}
	if v, _, _ := reg.GetString(`Software\Classes\.bi`, ""); v != "VSCode.bi" {
		t.Errorf(".bi = %q, want the user's VSCode.bi kept", v)
	}
	if _, _, err := reg.GetString(`Software\Classes\.bi\OpenWithProgids`, progID); err != nil {
		t.Error("Bismuth.Source not offered under Open with")
	}
	if _, _, err := reg.GetString("Environment", "Path"); err == nil {
		t.Error("--no-modify-path wrote Path")
	}
	if err := Uninstall(o); err != nil {
		t.Fatal(err)
	}
	if v, _, _ := reg.GetString(`Software\Classes\.bi`, ""); v != "VSCode.bi" {
		t.Errorf(".bi after uninstall = %q", v)
	}
}

func TestWindowsRegistryRoot(t *testing.T) {
	reg := NewMemRegistry()
	o := winOpts(t, reg, fakeTools(t, "windows", "1", false))
	o.RegistryRoot = `Software\BismuthTest`
	if err := Install(o); err != nil {
		t.Fatal(err)
	}
	if ks := reg.Keys("Environment"); len(ks) != 0 {
		t.Errorf("wrote the real Environment key: %v", ks)
	}
	if ks := reg.Keys(`Software\Classes`); len(ks) != 0 {
		t.Errorf("wrote the real Classes key: %v", ks)
	}
	if _, _, err := reg.GetString(`Software\BismuthTest\Environment`, "Path"); err != nil {
		t.Error(err)
	}
	if v, _, _ := reg.GetString(`Software\BismuthTest\Classes\.bi`, ""); v != progID {
		t.Errorf(".bi under the test root = %q", v)
	}
}

func TestRealRegistry(t *testing.T) {
	if runtime.GOOS != "windows" {
		t.Skip("Windows registry")
	}
	root := fmt.Sprintf(`Software\BismuthTest-%d`, os.Getpid())
	reg, _ := systemRegistry(false)
	t.Cleanup(func() { reg.DeleteTree(root) })
	var out bytes.Buffer
	local := t.TempDir()
	o := Options{Source: fakeTools(t, "windows", "1", true), Version: "0.1.1", RegistryRoot: root, Out: &out,
		Getenv: env{"LOCALAPPDATA": local}.get}
	for i := 0; i < 2; i++ {
		if err := Install(o); err != nil {
			t.Fatal(err)
		}
	}
	p, _, err := reg.GetString(root+`\Environment`, "Path")
	if err != nil || count(strings.ToLower(p), strings.ToLower(local)) != 1 {
		t.Errorf("Path = %q, %v", p, err)
	}
	if err := Uninstall(o); err != nil {
		t.Fatal(err)
	}
	if ok, _, _ := reg.KeyInfo(root + `\Classes\Bismuth.Source`); ok {
		t.Error("Bismuth.Source left")
	}
}

func TestCompareVersions(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want int
	}{
		{"0.1.23", "0.1.23", 0},
		{"v0.1.23", "0.1.9", 1},
		{"0.1.9", "0.1.23", -1},
		{"0.0.0-ci.5", "0.1.1", -1},
		{"0.1.1-rc.1", "0.1.1", -1},
		{"0.0.0-ci.10", "0.0.0-ci.9", 1},
		{"0.2", "0.1.99", 1},
	} {
		if got := CompareVersions(c.a, c.b); got != c.want {
			t.Errorf("CompareVersions(%s, %s) = %d, want %d", c.a, c.b, got, c.want)
		}
	}
}

func TestSafeJoin(t *testing.T) {
	for _, bad := range []string{"../x", "a/../../x", "/etc/passwd"} {
		if _, err := safeJoin(t.TempDir(), bad); err == nil {
			t.Errorf("safeJoin accepted %q", bad)
		}
	}
}

// release serves a fake release whose bic is a shell script that records
// how it was run.
func release(t *testing.T, ver string, corrupt bool) (*httptest.Server, string) {
	marker := filepath.Join(t.TempDir(), "ran")
	pkg := fmt.Sprintf("bic-%s-linux-x86_64", ver)
	var buf bytes.Buffer
	gz := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gz)
	script := fmt.Sprintf("#!/bin/sh\necho \"$@\" > %q\n", marker)
	tw.WriteHeader(&tar.Header{Name: pkg + "/", Typeflag: tar.TypeDir, Mode: 0o755})
	tw.WriteHeader(&tar.Header{Name: pkg + "/bic", Typeflag: tar.TypeReg, Mode: 0o755, Size: int64(len(script))})
	tw.Write([]byte(script))
	tw.Close()
	gz.Close()
	data := buf.Bytes()
	sum := sha256.Sum256(data)
	sums := hex.EncodeToString(sum[:]) + "  " + pkg + ".tar.gz\n"
	if corrupt {
		sums = strings.Repeat("0", 64) + "  " + pkg + ".tar.gz\n"
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/api/releases", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintf(w, `[{"tag_name":"v99.0.0","draft":true},{"tag_name":"v%s","draft":false,"prerelease":false},{"tag_name":"v0.0.1"}]`, ver)
	})
	mux.HandleFunc("/download/v"+ver+"/SHA256SUMS", func(w http.ResponseWriter, r *http.Request) { w.Write([]byte(sums)) })
	mux.HandleFunc("/download/v"+ver+"/"+pkg+".tar.gz", func(w http.ResponseWriter, r *http.Request) { w.Write(data) })
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)
	return srv, marker
}

func upgradeOpts(srv *httptest.Server, have string) UpgradeOptions {
	var out bytes.Buffer
	return UpgradeOptions{
		Options: Options{GOOS: "linux", Home: os.TempDir(), Prefix: os.TempDir() + "/none", Version: have, Out: &out, Getenv: env{}.get},
		GOARCH:  "amd64", API: srv.URL + "/api/releases", Download: srv.URL + "/download",
		InstallArgs: []string{"--prefix", "/somewhere"},
	}
}

func TestUpgrade(t *testing.T) {
	skipWindows(t)
	srv, marker := release(t, "0.1.40", false)
	u := upgradeOpts(srv, "0.1.30")
	if err := Upgrade(u); err != nil {
		t.Fatalf("%v\n%s", err, u.Out)
	}
	if got := read(t, marker); got != "install --prefix /somewhere\n" {
		t.Errorf("the new bic ran with %q", got)
	}

	os.Remove(marker)
	u = upgradeOpts(srv, "0.1.40")
	if err := Upgrade(u); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(marker); err == nil {
		t.Error("upgraded although up to date")
	}
	if !strings.Contains(u.Out.(*bytes.Buffer).String(), "up to date") {
		t.Errorf("report:\n%s", u.Out)
	}
	u.Force = true
	if err := Upgrade(u); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(marker); err != nil {
		t.Error("--force did not reinstall")
	}
	u = upgradeOpts(srv, "0.1.50")
	u.Want = "0.1.40"
	if err := Upgrade(u); err == nil {
		t.Error("installed an older version without --force")
	}
}

func TestUpgradeRejectsBadChecksum(t *testing.T) {
	skipWindows(t)
	srv, marker := release(t, "0.1.40", true)
	u := upgradeOpts(srv, "0.1.30")
	err := Upgrade(u)
	if err == nil || !strings.Contains(err.Error(), "SHA256SUMS says") {
		t.Fatalf("err = %v", err)
	}
	if _, err := os.Stat(marker); err == nil {
		t.Error("ran a package that failed its checksum")
	}
}

func TestUpgradeFromFileMirror(t *testing.T) {
	skipWindows(t)
	srv, marker := release(t, "0.1.41", false)
	mirror := t.TempDir()
	for _, p := range []string{"/api/releases", "/download/v0.1.41/SHA256SUMS", "/download/v0.1.41/bic-0.1.41-linux-x86_64.tar.gz"} {
		resp, err := http.Get(srv.URL + p)
		if err != nil {
			t.Fatal(err)
		}
		var b bytes.Buffer
		b.ReadFrom(resp.Body)
		resp.Body.Close()
		os.MkdirAll(filepath.Dir(mirror+p), 0o755)
		os.WriteFile(mirror+p, b.Bytes(), 0o644)
	}
	u := upgradeOpts(srv, "0.1.30")
	u.API, u.Download = "", ""
	u.Getenv = env{"BISMUTH_RELEASES_API": "file://" + mirror + "/api/releases", "BISMUTH_DOWNLOAD": "file://" + mirror + "/download"}.get
	srv.Close()
	if err := Upgrade(u); err != nil {
		t.Fatalf("%v\n%s", err, u.Out)
	}
	if _, err := os.Stat(marker); err != nil {
		t.Error("the mirrored bic did not run")
	}
}
