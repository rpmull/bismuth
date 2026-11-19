package install

import (
	"archive/tar"
	"archive/zip"
	"bufio"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"
)

// Where releases come from. BISMUTH_RELEASES_API and BISMUTH_DOWNLOAD
// override them (install.sh and install.ps1 read the same variables), for
// a mirror or a test: file:// URLs work, with the API's list a JSON file.
const (
	DefaultReleasesAPI = "https://git.philab.io/api/v1/repos/ryan/bismuth/releases"
	DefaultDownload    = "https://git.philab.io/ryan/bismuth/releases/download"
)

// UpgradeOptions says which release to install and how.
type UpgradeOptions struct {
	Options
	// Want is the version to install ("0.1.30" or "v0.1.30"); "" is the
	// latest release.
	Want string
	// Force installs Want (or the latest) even when it isn't newer than
	// what is installed.
	Force bool
	// InstallArgs are passed to the downloaded bic's install command.
	InstallArgs []string
	// API is the releases list (default BISMUTH_RELEASES_API or
	// DefaultReleasesAPI); Download is the base of the release files,
	// which are at Download/<tag>/<file>.
	API, Download string
	GOARCH        string
	Client        *http.Client
}

// Upgrade downloads a release package for this machine, checks it
// against the release's SHA256SUMS and runs the bic inside it with
// `install`, so the new version installs itself over the old one.
func Upgrade(u UpgradeOptions) error {
	if err := u.defaults(); err != nil {
		return err
	}
	if u.GOARCH == "" {
		u.GOARCH = runtime.GOARCH
	}
	if u.API == "" {
		u.API = firstNonEmpty(u.Getenv("BISMUTH_RELEASES_API"), DefaultReleasesAPI)
	}
	if u.Download == "" {
		u.Download = firstNonEmpty(u.Getenv("BISMUTH_DOWNLOAD"), DefaultDownload)
	}
	if u.Client == nil {
		u.Client = &http.Client{Timeout: 5 * time.Minute}
	}
	l, err := resolve(&u.Options)
	if err != nil {
		return err
	}
	have := u.Version
	if m := l.ReadManifest(); m != nil && m.Version != "" {
		have = m.Version
	}
	var tag string
	if u.Want != "" {
		tag = "v" + strings.TrimPrefix(u.Want, "v")
	} else if tag, err = latestTag(u.Client, u.API); err != nil {
		return err
	}
	ver := strings.TrimPrefix(tag, "v")
	if !u.Force {
		switch c := CompareVersions(ver, have); {
		case c == 0:
			fmt.Fprintf(u.Out, "bic %s is up to date\n", have)
			return nil
		case c < 0 && u.Want == "":
			fmt.Fprintf(u.Out, "bic %s is newer than the latest release (%s); nothing to do\n", have, ver)
			return nil
		case c < 0:
			return fmt.Errorf("%s is older than the installed %s; use --force to install it anyway", ver, have)
		}
	}
	plat, ext, err := Platform(u.GOOS, u.GOARCH)
	if err != nil {
		return err
	}
	pkg := fmt.Sprintf("bic-%s-%s%s", ver, plat, ext)
	base := strings.TrimRight(u.Download, "/") + "/" + tag + "/"
	sums, err := fetchBytes(u.Client, base+"SHA256SUMS")
	if err != nil {
		return err
	}
	want, err := sumFor(sums, pkg)
	if err != nil {
		return fmt.Errorf("%s: %w", base+"SHA256SUMS", err)
	}
	tmp, err := os.MkdirTemp("", "bic-upgrade-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(tmp)
	fmt.Fprintf(u.Out, "downloading %s\n", base+pkg)
	archive := filepath.Join(tmp, pkg)
	got, err := download(u.Client, base+pkg, archive)
	if err != nil {
		return err
	}
	if got != want {
		return fmt.Errorf("%s: SHA-256 is %s, SHA256SUMS says %s; not installing it", pkg, got, want)
	}
	fmt.Fprintf(u.Out, "checked %s against SHA256SUMS\n", pkg)
	dir := filepath.Join(tmp, "x")
	if ext == ".zip" {
		err = unzip(archive, dir)
	} else {
		err = untar(archive, dir)
	}
	if err != nil {
		return fmt.Errorf("unpacking %s: %w", pkg, err)
	}
	bic := filepath.Join(dir, strings.TrimSuffix(pkg, ext), l.Exe("bic"))
	if _, err := os.Stat(bic); err != nil {
		return fmt.Errorf("%s has no %s", pkg, l.Exe("bic"))
	}
	c := exec.Command(bic, append([]string{"install"}, u.InstallArgs...)...)
	c.Stdout, c.Stderr = u.Out, u.Out
	if err := c.Run(); err != nil {
		return fmt.Errorf("bic %s install: %w", ver, err)
	}
	return nil
}

func firstNonEmpty(s ...string) string {
	for _, x := range s {
		if x != "" {
			return x
		}
	}
	return ""
}

// Platform names the release package for an OS and architecture: the
// part after bic-VERSION- and the archive's extension.
func Platform(goos, goarch string) (string, string, error) {
	switch goos + "/" + goarch {
	case "linux/amd64":
		return "linux-x86_64", ".tar.gz", nil
	case "linux/arm64":
		return "linux-arm64", ".tar.gz", nil
	case "windows/amd64", "windows/arm64": // Windows 11 on Arm runs x64 programs
		return "windows-x86_64", ".zip", nil
	case "darwin/amd64":
		return "macos-x86_64", ".tar.gz", nil
	case "darwin/arm64":
		return "macos-arm64", ".tar.gz", nil
	}
	return "", "", fmt.Errorf("no bic release for %s/%s", goos, goarch)
}

// CompareVersions orders versions such as 0.1.23 and 0.0.0-ci.5: numeric
// parts compared as numbers, and a version with a -suffix before the same
// version without one. It returns -1, 0 or 1.
func CompareVersions(a, b string) int {
	a, b = strings.TrimPrefix(a, "v"), strings.TrimPrefix(b, "v")
	am, apre, _ := strings.Cut(a, "-")
	bm, bpre, _ := strings.Cut(b, "-")
	if c := compareDotted(am, bm); c != 0 {
		return c
	}
	switch {
	case apre == bpre:
		return 0
	case apre == "":
		return 1
	case bpre == "":
		return -1
	}
	return compareDotted(apre, bpre)
}

func compareDotted(a, b string) int {
	as, bs := strings.Split(a, "."), strings.Split(b, ".")
	for i := 0; i < len(as) || i < len(bs); i++ {
		var x, y string
		if i < len(as) {
			x = as[i]
		}
		if i < len(bs) {
			y = bs[i]
		}
		xn, xerr := strconv.Atoi(x)
		yn, yerr := strconv.Atoi(y)
		switch {
		case xerr == nil && yerr == nil:
			if xn != yn {
				if xn < yn {
					return -1
				}
				return 1
			}
		case x != y:
			if x < y {
				return -1
			}
			return 1
		}
	}
	return 0
}

// latestTag returns the newest published release's tag from the releases
// list.
func latestTag(c *http.Client, api string) (string, error) {
	b, err := fetchBytes(c, api)
	if err != nil {
		return "", err
	}
	var rels []struct {
		Tag        string `json:"tag_name"`
		Draft      bool   `json:"draft"`
		Prerelease bool   `json:"prerelease"`
	}
	if err := json.Unmarshal(b, &rels); err != nil {
		return "", fmt.Errorf("%s: %w", api, err)
	}
	best := ""
	for _, r := range rels {
		if r.Draft || r.Prerelease || !strings.HasPrefix(r.Tag, "v") {
			continue
		}
		if best == "" || CompareVersions(r.Tag, best) > 0 {
			best = r.Tag
		}
	}
	if best == "" {
		return "", fmt.Errorf("%s lists no releases", api)
	}
	return best, nil
}

// sumFor finds file's SHA-256 in a SHA256SUMS file.
func sumFor(sums []byte, file string) (string, error) {
	sc := bufio.NewScanner(strings.NewReader(string(sums)))
	for sc.Scan() {
		f := strings.Fields(sc.Text())
		if len(f) == 2 && strings.TrimPrefix(f[1], "*") == file {
			return strings.ToLower(f[0]), nil
		}
	}
	return "", fmt.Errorf("no checksum for %s", file)
}

// open reads an http(s) or file URL.
func open(c *http.Client, raw string) (io.ReadCloser, error) {
	u, err := url.Parse(raw)
	if err != nil {
		return nil, err
	}
	if u.Scheme == "file" {
		p := u.Path
		if len(p) > 2 && p[0] == '/' && p[2] == ':' { // file:///C:/...
			p = p[1:]
		}
		return os.Open(filepath.FromSlash(p))
	}
	resp, err := c.Get(raw)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		resp.Body.Close()
		return nil, fmt.Errorf("%s: %s", raw, resp.Status)
	}
	return resp.Body, nil
}

func fetchBytes(c *http.Client, raw string) ([]byte, error) {
	r, err := open(c, raw)
	if err != nil {
		return nil, err
	}
	defer r.Close()
	return io.ReadAll(io.LimitReader(r, 16<<20))
}

// download saves a URL to path and returns its SHA-256.
func download(c *http.Client, raw, path string) (string, error) {
	r, err := open(c, raw)
	if err != nil {
		return "", err
	}
	defer r.Close()
	f, err := os.Create(path)
	if err != nil {
		return "", err
	}
	h := sha256.New()
	_, err = io.Copy(io.MultiWriter(f, h), r)
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		return "", fmt.Errorf("downloading %s: %w", raw, err)
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// safeJoin joins an archive member's name to dir, refusing names that
// would land outside it.
func safeJoin(dir, name string) (string, error) {
	name = filepath.FromSlash(name)
	if filepath.IsAbs(name) || filepath.VolumeName(name) != "" {
		return "", fmt.Errorf("archive member %q is an absolute path", name)
	}
	p := filepath.Join(dir, name)
	if rel, err := filepath.Rel(dir, p); err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return "", fmt.Errorf("archive member %q is outside the archive", name)
	}
	return p, nil
}

func writeMember(p string, r io.Reader, mode os.FileMode) error {
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		return err
	}
	f, err := os.OpenFile(p, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, mode)
	if err != nil {
		return err
	}
	_, err = io.Copy(f, r)
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	return err
}

func untar(archive, dir string) error {
	f, err := os.Open(archive)
	if err != nil {
		return err
	}
	defer f.Close()
	gz, err := gzip.NewReader(f)
	if err != nil {
		return err
	}
	tr := tar.NewReader(gz)
	for {
		h, err := tr.Next()
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
		p, err := safeJoin(dir, h.Name)
		if err != nil {
			return err
		}
		switch h.Typeflag {
		case tar.TypeDir:
			if err := os.MkdirAll(p, 0o755); err != nil {
				return err
			}
		case tar.TypeReg:
			if err := writeMember(p, tr, os.FileMode(h.Mode)&0o777|0o600); err != nil {
				return err
			}
		}
	}
}

func unzip(archive, dir string) error {
	z, err := zip.OpenReader(archive)
	if err != nil {
		return err
	}
	defer z.Close()
	for _, zf := range z.File {
		p, err := safeJoin(dir, zf.Name)
		if err != nil {
			return err
		}
		if zf.FileInfo().IsDir() {
			if err := os.MkdirAll(p, 0o755); err != nil {
				return err
			}
			continue
		}
		r, err := zf.Open()
		if err != nil {
			return err
		}
		err = writeMember(p, r, 0o755)
		r.Close()
		if err != nil {
			return err
		}
	}
	return nil
}
