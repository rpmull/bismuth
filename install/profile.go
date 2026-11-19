package install

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// PATH on Linux and macOS works as rustup's does: a small env script
// (~/.local/share/bismuth/env) puts the bin directory first on PATH unless
// it is already there, and the shell profiles source it with one line
// each. fish gets a conf.d file instead. Nothing is written when the bin
// directory is already on PATH, and a profile that already sources the
// script is left alone, so PATH never holds the directory twice.

func (l *Layout) envScript() string { return filepath.Join(l.State, "env") }

// onPath reports whether dir is one of the entries of the PATH list.
func onPath(list, dir string, sep string, norm func(string) string) bool {
	want := norm(dir)
	for _, e := range strings.Split(list, sep) {
		if e != "" && norm(e) == want {
			return true
		}
	}
	return false
}

func cleanUnix(p string) string { return filepath.Clean(strings.TrimSpace(p)) }

// shQuote quotes s for a POSIX shell inside double quotes, keeping $HOME
// expandable when the caller put it there.
func shQuote(s string) string {
	r := strings.NewReplacer(`\`, `\\`, `"`, `\"`, "`", "\\`")
	return `"` + r.Replace(s) + `"`
}

// homeRel writes p as $HOME/... when it is under the home directory, so
// profiles keep working if the home directory moves.
func (l *Layout) homeRel(p string) string {
	q := strings.NewReplacer(`$`, `\$`).Replace(p)
	if l.Home != "" {
		if rel, err := filepath.Rel(l.Home, p); err == nil && !strings.HasPrefix(rel, "..") {
			return shQuote("$HOME/" + filepath.ToSlash(strings.NewReplacer(`$`, `\$`).Replace(rel)))
		}
	}
	return shQuote(q)
}

func (l *Layout) envScriptText() string {
	bin := l.homeRel(l.Bin)
	inner := strings.TrimSuffix(strings.TrimPrefix(bin, `"`), `"`)
	return fmt.Sprintf(`#!/bin/sh
# Bismuth: puts bic and bils on PATH. Written by "bic install", which
# sources it from your shell profiles; "bic uninstall" removes both.
case ":${PATH}:" in
    *:"%s":*) ;;
    *) export PATH="%s:$PATH" ;;
esac
`, inner, inner)
}

func (l *Layout) sourceLine() string { return ". " + l.homeRel(l.envScript()) }

func fishQuote(s string) string {
	return `'` + strings.NewReplacer(`\`, `\\`, `'`, `\'`).Replace(s) + `'`
}

func (l *Layout) fishText() string {
	b := fishQuote(l.Bin)
	return fmt.Sprintf(`# Bismuth: puts bic and bils on PATH. Written by "bic install";
# "bic uninstall" removes it.
if not contains -- %s $PATH
    set -gx PATH %s $PATH
end
`, b, b)
}

func configHome(o *Options, l *Layout) string {
	if x := o.Getenv("XDG_CONFIG_HOME"); filepath.IsAbs(x) {
		return x
	}
	return filepath.Join(l.Home, ".config")
}

func (l *Layout) fishFile(o *Options) string {
	return filepath.Join(configHome(o, l), "fish", "conf.d", "bismuth.fish")
}

func exists(p string) bool {
	_, err := os.Stat(p)
	return err == nil
}

// profiles lists the shell startup files that should source the env
// script: ~/.profile always (sh, dash, and bash and zsh login shells
// without their own), the bash files that exist (each shadows .profile for
// bash), and zsh's .zshenv when zsh is in use (always on macOS, where it
// is the default shell).
func profiles(o *Options, l *Layout) []string {
	h := l.Home
	ps := []string{filepath.Join(h, ".profile")}
	for _, f := range []string{".bash_profile", ".bash_login", ".bashrc"} {
		if p := filepath.Join(h, f); exists(p) {
			ps = append(ps, p)
		}
	}
	zdot := zdotdir(o, l)
	if strings.HasSuffix(o.Getenv("SHELL"), "zsh") || l.GOOS == "darwin" ||
		exists(filepath.Join(zdot, ".zshrc")) || exists(filepath.Join(zdot, ".zshenv")) {
		ps = append(ps, filepath.Join(zdot, ".zshenv"))
	}
	return ps
}

func zdotdir(o *Options, l *Layout) string {
	if z := o.Getenv("ZDOTDIR"); filepath.IsAbs(z) {
		return z
	}
	return l.Home
}

// allProfiles is every file uninstall looks in.
func allProfiles(o *Options, l *Layout) []string {
	h := l.Home
	ps := []string{".profile", ".bash_profile", ".bash_login", ".bashrc", ".zshenv", ".zshrc"}
	for i, f := range ps {
		ps[i] = filepath.Join(h, f)
	}
	if z := zdotdir(o, l); z != h {
		ps = append(ps, filepath.Join(z, ".zshenv"), filepath.Join(z, ".zshrc"))
	}
	return ps
}

func addProfilePath(o *Options, l *Layout) error {
	if onPath(o.Getenv("PATH"), l.Bin, ":", cleanUnix) {
		fmt.Fprintf(o.Out, "%s is already on PATH\n", l.tilde(l.Bin))
		return nil
	}
	if l.System {
		fmt.Fprintf(o.Out, "note: %s is not on PATH; add it in /etc/profile or /etc/paths.d\n", l.Bin)
		return nil
	}
	if _, err := writeFileAtomic(l.envScript(), []byte(l.envScriptText()), 0o644); err != nil {
		return err
	}
	line := l.sourceLine()
	changed := false
	for _, p := range profiles(o, l) {
		added, err := appendLine(p, line)
		if err != nil {
			return err
		}
		if added {
			changed = true
			fmt.Fprintf(o.Out, "added %s to PATH in %s\n", l.tilde(l.Bin), l.tilde(p))
		}
	}
	if strings.HasSuffix(o.Getenv("SHELL"), "fish") || exists(filepath.Join(configHome(o, l), "fish")) {
		f := l.fishFile(o)
		w, err := writeFileAtomic(f, []byte(l.fishText()), 0o644)
		if err != nil {
			return err
		}
		if w {
			changed = true
			fmt.Fprintf(o.Out, "added %s to PATH in %s\n", l.tilde(l.Bin), l.tilde(f))
		}
	}
	if changed {
		fmt.Fprintf(o.Out, "open a new terminal to use bic, or run now:  %s\n", line)
	} else {
		fmt.Fprintf(o.Out, "your shell profiles already put %s on PATH; open a new terminal to use it\n", l.tilde(l.Bin))
	}
	return nil
}

func removeProfilePath(o *Options, l *Layout) error {
	line := l.sourceLine()
	for _, p := range allProfiles(o, l) {
		removed, err := removeLine(p, line)
		if err != nil {
			return err
		}
		if removed {
			fmt.Fprintf(o.Out, "removed %s from PATH in %s\n", l.tilde(l.Bin), l.tilde(p))
		}
	}
	if gone, err := removeFile(l.fishFile(o)); err != nil {
		return err
	} else if gone {
		fmt.Fprintf(o.Out, "removed %s\n", l.tilde(l.fishFile(o)))
	}
	_, err := removeFile(l.envScript())
	return err
}

// appendLine adds line to the end of file p unless a line of p already is
// line. It creates p when missing.
func appendLine(p, line string) (bool, error) {
	b, err := os.ReadFile(p)
	if err != nil && !os.IsNotExist(err) {
		return false, err
	}
	for _, l := range strings.Split(string(b), "\n") {
		if strings.TrimSpace(l) == line {
			return false, nil
		}
	}
	text := line + "\n"
	if len(b) > 0 && b[len(b)-1] != '\n' {
		text = "\n" + text
	}
	f, err := os.OpenFile(p, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o644)
	if err != nil {
		return false, err
	}
	_, err = f.WriteString(text)
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	return err == nil, err
}

// removeLine removes every line of p that is line, keeping the rest of
// the file as it was (and its permissions). A file left with nothing but
// whitespace is removed.
func removeLine(p, line string) (bool, error) {
	if r, err := filepath.EvalSymlinks(p); err == nil {
		p = r // a profile managed as a symlink stays one
	}
	b, err := os.ReadFile(p)
	if err != nil {
		if os.IsNotExist(err) {
			return false, nil
		}
		return false, err
	}
	lines := strings.SplitAfter(string(b), "\n")
	var kept []string
	removed := false
	for _, l := range lines {
		if strings.TrimSpace(l) == line {
			removed = true
			continue
		}
		kept = append(kept, l)
	}
	if !removed {
		return false, nil
	}
	rest := strings.Join(kept, "")
	if strings.TrimSpace(rest) == "" {
		return true, os.Remove(p)
	}
	fi, err := os.Stat(p)
	if err != nil {
		return false, err
	}
	_, err = writeFileAtomic(p, []byte(rest), fi.Mode().Perm())
	return true, err
}
