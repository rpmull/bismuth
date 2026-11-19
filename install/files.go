package install

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// placed says what placeFile did.
type placed int

const (
	placedNew       placed = iota // there was no file before
	placedUpdated                 // a different file was replaced
	placedUnchanged               // the same bytes were already there
	placedSelf                    // src is dst (an installed bic installing itself)
)

// placeFile puts a copy of src at dst atomically: the bytes go to a
// temporary file in dst's directory, which is then renamed over dst, so
// dst is always either the old file or the whole new one. On Windows a
// running executable can't be replaced or deleted, but it can be renamed:
// the old dst is moved aside to dst.old first (removed on the next
// install, once nothing runs it).
func placeFile(src, dst, goos string) (placed, error) {
	if si, err := os.Stat(src); err != nil {
		return 0, err
	} else if di, err := os.Stat(dst); err == nil && os.SameFile(si, di) {
		return placedSelf, nil
	}
	_, statErr := os.Lstat(dst)
	existed := statErr == nil
	if existed && sameContent(src, dst) {
		return placedUnchanged, nil
	}
	tmp, err := copyTemp(src, filepath.Dir(dst), "."+filepath.Base(dst)+".new-")
	if err != nil {
		return 0, err
	}
	if goos == "windows" && existed {
		aside, err := moveAside(dst)
		if err != nil {
			os.Remove(tmp)
			return 0, err
		}
		if err := os.Rename(tmp, dst); err != nil {
			os.Rename(aside, dst)
			os.Remove(tmp)
			return 0, err
		}
		os.Remove(aside) // fails while it runs; cleanAside gets it later
	} else if err := os.Rename(tmp, dst); err != nil {
		os.Remove(tmp)
		return 0, err
	}
	if existed {
		return placedUpdated, nil
	}
	return placedNew, nil
}

// copyTemp copies src into a new executable file in dir and syncs it.
func copyTemp(src, dir, pattern string) (string, error) {
	in, err := os.Open(src)
	if err != nil {
		return "", err
	}
	defer in.Close()
	f, err := os.CreateTemp(dir, pattern)
	if err != nil {
		return "", err
	}
	_, err = io.Copy(f, in)
	if err == nil {
		err = f.Sync()
	}
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err == nil {
		err = os.Chmod(f.Name(), 0o755)
	}
	if err != nil {
		os.Remove(f.Name())
		return "", err
	}
	return f.Name(), nil
}

// moveAside renames p to p.old (or p.old-N when an earlier p.old is still
// running and can't be removed) and returns the new name.
func moveAside(p string) (string, error) {
	for i := 0; i < 100; i++ {
		aside := p + ".old"
		if i > 0 {
			aside = fmt.Sprintf("%s.old-%d", p, i)
		}
		if _, err := os.Lstat(aside); err == nil {
			if os.Remove(aside) != nil {
				continue
			}
		}
		if err := os.Rename(p, aside); err != nil {
			return "", err
		}
		return aside, nil
	}
	return "", fmt.Errorf("can't move %s aside", p)
}

// cleanAside removes what moveAside and interrupted copies left in dir,
// skipping files still in use.
func cleanAside(dir string) {
	ents, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	for _, e := range ents {
		n := e.Name()
		for _, t := range tools {
			for _, exe := range []string{t, t + ".exe"} {
				if strings.HasPrefix(n, exe+".old") || strings.HasPrefix(n, "."+exe+".new-") {
					os.Remove(filepath.Join(dir, n))
				}
			}
		}
	}
}

func sameContent(a, b string) bool {
	ha, err := hashFile(a)
	if err != nil {
		return false
	}
	hb, err := hashFile(b)
	return err == nil && bytes.Equal(ha, hb)
}

func hashFile(p string) ([]byte, error) {
	f, err := os.Open(p)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return nil, err
	}
	return h.Sum(nil), nil
}

// writeFileAtomic writes data to p through a temporary file and a rename.
// It reports whether p changed.
func writeFileAtomic(p string, data []byte, perm os.FileMode) (bool, error) {
	if old, err := os.ReadFile(p); err == nil && bytes.Equal(old, data) {
		return false, nil
	}
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		return false, err
	}
	f, err := os.CreateTemp(filepath.Dir(p), "."+filepath.Base(p)+".new-")
	if err != nil {
		return false, err
	}
	_, err = f.Write(data)
	if err == nil {
		err = f.Sync()
	}
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err == nil {
		err = os.Chmod(f.Name(), perm)
	}
	if err == nil {
		err = os.Rename(f.Name(), p)
	}
	if err != nil {
		os.Remove(f.Name())
		return false, err
	}
	return true, nil
}

// removeFile removes p and reports whether it was there.
func removeFile(p string) (bool, error) {
	err := os.Remove(p)
	if err == nil {
		return true, nil
	}
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	return false, err
}

// removeEmptyDir removes dir if it is empty.
func removeEmptyDir(dir string) {
	if ents, err := os.ReadDir(dir); err == nil && len(ents) == 0 {
		os.Remove(dir)
	}
}

// Manifest is what install.json records about an install.
type Manifest struct {
	Version   string    `json:"version"`
	Bin       string    `json:"bin"`
	Tools     []string  `json:"tools"`
	Installed time.Time `json:"installed"`
}

func (l *Layout) manifestPath() string { return filepath.Join(l.State, "install.json") }

// ReadManifest returns the install recorded in the layout, or nil.
func (l *Layout) ReadManifest() *Manifest {
	b, err := os.ReadFile(l.manifestPath())
	if err != nil {
		return nil
	}
	var m Manifest
	if json.Unmarshal(b, &m) != nil {
		return nil
	}
	return &m
}

func (l *Layout) writeManifest(m *Manifest) error {
	b, err := json.MarshalIndent(m, "", "  ")
	if err != nil {
		return err
	}
	_, err = writeFileAtomic(l.manifestPath(), append(b, '\n'), 0o644)
	return err
}
