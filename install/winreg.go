package install

import (
	"errors"
	"fmt"
	"io"
	"path/filepath"
	"sort"
	"strings"
)

// Windows: PATH is the Path value of HKCU\Environment (HKLM's Session
// Manager\Environment with --system), followed by a WM_SETTINGCHANGE
// broadcast so Explorer and new terminals see it, as rustup and the Go and
// Node installers do. .bi files get a ProgID, Bismuth.Source, under
// Software\Classes.

// Registry is the part of the Windows registry install uses. Keys are
// paths under one hive (HKCU, or HKLM with --system), such as
// `Software\Classes\.bi`; the value name "" is a key's default value.
type Registry interface {
	// GetString reads a REG_SZ or REG_EXPAND_SZ value (expand reports
	// which). It returns ErrNotFound when the key or value is missing.
	GetString(key, name string) (val string, expand bool, err error)
	// SetString writes a value, creating the key and its parents.
	SetString(key, name, val string, expand bool) error
	// DeleteValue removes a value; a missing one is not an error.
	DeleteValue(key, name string) error
	// KeyInfo reports whether key exists and whether it has no values and
	// no subkeys.
	KeyInfo(key string) (exists, empty bool, err error)
	// DeleteKey removes an empty key; DeleteTree removes a key and
	// everything under it. A missing key is not an error.
	DeleteKey(key string) error
	DeleteTree(key string) error
}

// ErrNotFound is what a Registry returns for a missing key or value.
var ErrNotFound = errors.New("registry: not found")

const progID = "Bismuth.Source"

// winReg is a Registry with the keys install uses resolved.
type winReg struct {
	Registry
	env     string // the key holding Path
	classes string // Software\Classes
	hive    string // for messages
	live    bool   // the real registry and real keys: broadcast changes
}

func (o *Options) registry(l *Layout) (*winReg, error) {
	r := &winReg{Registry: o.Registry, env: "Environment", classes: `Software\Classes`, hive: "HKCU"}
	if o.System {
		r.env = `SYSTEM\CurrentControlSet\Control\Session Manager\Environment`
		r.hive = "HKLM"
	}
	if o.Registry == nil {
		reg, err := systemRegistry(o.System)
		if err != nil {
			return nil, err
		}
		r.Registry = reg
		r.live = o.RegistryRoot == ""
	}
	if root := strings.Trim(o.RegistryRoot, `\`); root != "" {
		r.env = root + `\Environment`
		r.classes = root + `\Classes`
	}
	return r, nil
}

func (r *winReg) notifyEnv() {
	if r.live {
		broadcastEnvironment()
	}
}

func (r *winReg) notifyAssoc() {
	if r.live {
		notifyAssociations()
	}
}

// expandWin expands %NAME% references as REG_EXPAND_SZ values are.
func expandWin(s string, getenv func(string) string) string {
	var b strings.Builder
	for {
		i := strings.IndexByte(s, '%')
		if i < 0 {
			break
		}
		j := strings.IndexByte(s[i+1:], '%')
		if j < 0 {
			break
		}
		name := s[i+1 : i+1+j]
		if v := getenv(name); name != "" && v != "" {
			b.WriteString(s[:i])
			b.WriteString(v)
		} else {
			b.WriteString(s[:i+2+j])
		}
		s = s[i+2+j:]
	}
	b.WriteString(s)
	return b.String()
}

func normWin(getenv func(string) string) func(string) string {
	return func(p string) string {
		p = strings.Trim(strings.TrimSpace(expandWin(p, getenv)), `"`)
		p = strings.ReplaceAll(p, "/", `\`)
		return strings.ToLower(strings.TrimRight(p, `\`))
	}
}

func addWindowsPath(o *Options, r *winReg, l *Layout) error {
	val, expand, err := r.GetString(r.env, "Path")
	if errors.Is(err, ErrNotFound) {
		val, expand, err = "", true, nil
	}
	if err != nil {
		return err
	}
	where := r.hive + `\` + r.env
	if onPath(val, l.Bin, ";", normWin(o.Getenv)) {
		fmt.Fprintf(o.Out, "%s is already on your Path (%s)\n", l.Bin, where)
		return nil
	}
	nv := strings.TrimRight(val, ";")
	if nv != "" {
		nv += ";"
	}
	nv += l.Bin
	if err := r.SetString(r.env, "Path", nv, expand); err != nil {
		return err
	}
	fmt.Fprintf(o.Out, "added %s to your Path (%s); open a new terminal to use bic\n", l.Bin, where)
	r.notifyEnv()
	return nil
}

func removeWindowsPath(o *Options, r *winReg, l *Layout) error {
	val, expand, err := r.GetString(r.env, "Path")
	if errors.Is(err, ErrNotFound) {
		return nil
	}
	if err != nil {
		return err
	}
	norm := normWin(o.Getenv)
	want := norm(l.Bin)
	var kept []string
	removed := false
	for _, e := range strings.Split(val, ";") {
		if e != "" && norm(e) == want {
			removed = true
			continue
		}
		kept = append(kept, e)
	}
	if !removed {
		return nil
	}
	nv := strings.Join(kept, ";")
	if strings.Trim(nv, ";") == "" {
		err = r.DeleteValue(r.env, "Path")
	} else {
		err = r.SetString(r.env, "Path", nv, expand)
	}
	if err != nil {
		return err
	}
	fmt.Fprintf(o.Out, "removed %s from your Path (%s\\%s)\n", l.Bin, r.hive, r.env)
	r.notifyEnv()
	return nil
}

// setIfChanged writes a value unless it already holds val, and reports
// whether it wrote.
func setIfChanged(r Registry, key, name, val string, expand bool) (bool, error) {
	cur, curExpand, err := r.GetString(key, name)
	if err == nil && cur == val && curExpand == expand {
		return false, nil
	}
	if err != nil && !errors.Is(err, ErrNotFound) {
		return false, err
	}
	return true, r.SetString(key, name, val, expand)
}

// registerWindows writes the .bi association: the extension key points to
// Bismuth.Source (unless the user already set another default, which is
// kept: Bismuth.Source is then only offered under Open with), and the
// ProgID carries the icon and the open, edit and "Run with bic" verbs.
func registerWindows(r *winReg, l *Layout, icon string, out io.Writer) (bool, error) {
	ext := r.classes + `\.bi`
	prog := r.classes + `\` + progID
	bic := filepath.Join(l.Bin, l.Exe("bic"))
	notepad := `"%SystemRoot%\System32\notepad.exe" "%1"`
	type val struct {
		key, name, v string
		expand       bool
	}
	var vals []val
	cur, _, err := r.GetString(ext, "")
	switch {
	case errors.Is(err, ErrNotFound) || err == nil && (cur == "" || cur == progID):
		vals = append(vals, val{ext, "", progID, false})
	case err != nil:
		return false, err
	default:
		fmt.Fprintf(out, "note: .bi files already open with %s; Bismuth.Source is added to Open with\n", cur)
	}
	if ct, _, err := r.GetString(ext, "Content Type"); errors.Is(err, ErrNotFound) || ct == mimeType {
		vals = append(vals, val{ext, "Content Type", mimeType, false})
	}
	if pt, _, err := r.GetString(ext, "PerceivedType"); errors.Is(err, ErrNotFound) || pt == "text" {
		vals = append(vals, val{ext, "PerceivedType", "text", false})
	}
	vals = append(vals,
		val{ext + `\OpenWithProgids`, progID, "", false},
		val{prog, "", "Bismuth source file", false},
		val{prog + `\DefaultIcon`, "", icon, false},
		val{prog + `\shell`, "", "open", false},
		val{prog + `\shell\open\command`, "", notepad, true},
		val{prog + `\shell\edit\command`, "", notepad, true},
		val{prog + `\shell\run`, "", "Run with bic", false},
		val{prog + `\shell\run`, "MUIVerb", "Run with bic", false},
		// cmd /k keeps the console open on the program's output; it strips
		// the outer quotes, leaving "bic.exe" run "file.bi"
		val{prog + `\shell\run\command`, "", `"%ComSpec%" /k ""` + bic + `" run "%1""`, true},
	)
	changed := false
	for _, v := range vals {
		w, err := setIfChanged(r, v.key, v.name, v.v, v.expand)
		if err != nil {
			return changed, err
		}
		changed = changed || w
	}
	return changed, nil
}

// unregisterWindows removes Bismuth.Source and the parts of the .bi key
// that point to it, leaving anything else (another program's default, an
// editor's OpenWithProgids entry) in place.
func unregisterWindows(r *winReg) (bool, error) {
	ext := r.classes + `\.bi`
	prog := r.classes + `\` + progID
	changed := false
	if ok, _, err := r.KeyInfo(prog); err != nil {
		return false, err
	} else if ok {
		if err := r.DeleteTree(prog); err != nil {
			return false, err
		}
		changed = true
	}
	ours := false
	if cur, _, err := r.GetString(ext, ""); err == nil && cur == progID {
		ours = true
		if err := r.DeleteValue(ext, ""); err != nil {
			return changed, err
		}
		changed = true
	}
	if ct, _, err := r.GetString(ext, "Content Type"); err == nil && ct == mimeType {
		if err := r.DeleteValue(ext, "Content Type"); err != nil {
			return changed, err
		}
		changed = true
	}
	if pt, _, err := r.GetString(ext, "PerceivedType"); err == nil && pt == "text" && ours {
		if err := r.DeleteValue(ext, "PerceivedType"); err != nil {
			return changed, err
		}
	}
	owp := ext + `\OpenWithProgids`
	if _, _, err := r.GetString(owp, progID); err == nil {
		if err := r.DeleteValue(owp, progID); err != nil {
			return changed, err
		}
		changed = true
	}
	for _, k := range []string{owp, ext} {
		if ok, empty, err := r.KeyInfo(k); err != nil {
			return changed, err
		} else if ok && empty {
			if err := r.DeleteKey(k); err != nil {
				return changed, err
			}
		}
	}
	return changed, nil
}

// MemRegistry is an in-memory Registry for tests. Key and value names are
// case-insensitive, as in the real registry.
type MemRegistry struct {
	keys map[string]map[string]memValue
}

type memValue struct {
	v      string
	expand bool
}

func NewMemRegistry() *MemRegistry { return &MemRegistry{keys: map[string]map[string]memValue{}} }

func memKey(k string) string { return strings.ToLower(strings.Trim(k, `\`)) }

func (m *MemRegistry) GetString(key, name string) (string, bool, error) {
	vs, ok := m.keys[memKey(key)]
	if !ok {
		return "", false, ErrNotFound
	}
	v, ok := vs[strings.ToLower(name)]
	if !ok {
		return "", false, ErrNotFound
	}
	return v.v, v.expand, nil
}

func (m *MemRegistry) SetString(key, name, val string, expand bool) error {
	k := memKey(key)
	for p := k; p != ""; {
		if _, ok := m.keys[p]; !ok {
			m.keys[p] = map[string]memValue{}
		}
		i := strings.LastIndexByte(p, '\\')
		if i < 0 {
			break
		}
		p = p[:i]
	}
	m.keys[k][strings.ToLower(name)] = memValue{val, expand}
	return nil
}

func (m *MemRegistry) DeleteValue(key, name string) error {
	if vs, ok := m.keys[memKey(key)]; ok {
		delete(vs, strings.ToLower(name))
	}
	return nil
}

func (m *MemRegistry) KeyInfo(key string) (bool, bool, error) {
	k := memKey(key)
	vs, ok := m.keys[k]
	if !ok {
		return false, false, nil
	}
	for o := range m.keys {
		if strings.HasPrefix(o, k+`\`) {
			return true, false, nil
		}
	}
	return true, len(vs) == 0, nil
}

func (m *MemRegistry) DeleteKey(key string) error {
	if ok, empty, _ := m.KeyInfo(key); ok && !empty {
		return fmt.Errorf("registry: %s is not empty", key)
	}
	delete(m.keys, memKey(key))
	return nil
}

func (m *MemRegistry) DeleteTree(key string) error {
	k := memKey(key)
	for o := range m.keys {
		if o == k || strings.HasPrefix(o, k+`\`) {
			delete(m.keys, o)
		}
	}
	return nil
}

// Keys lists the keys under prefix, for tests.
func (m *MemRegistry) Keys(prefix string) []string {
	p := memKey(prefix)
	var ks []string
	for k := range m.keys {
		if k == p || strings.HasPrefix(k, p+`\`) {
			ks = append(ks, k)
		}
	}
	sort.Strings(ks)
	return ks
}
