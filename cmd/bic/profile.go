package main

import (
	"flag"
	"fmt"
	"strings"
)

// A profile is what one build asks of the optimizer and the backend. The
// default is the optimized, checked build; --debug and --release name the
// other two profiles, and the gcc-style flags (-O0..-O3, -Os, -Og, -g) and
// --unchecked adjust whichever profile was picked. See "Optimization levels
// and build profiles" in docs/compiler.md.
type profile struct {
	name      string // "default", "debug" or "release"
	level     int    // optimizer level 0-3
	size      bool   // -Os: level 2 tuned for code size
	g         bool   // -g: frame pointers now, debug information later
	unchecked bool   // --unchecked: no bounds, division or conversion checks
}

var profiles = map[string]profile{
	"default": {name: "default", level: 2},
	"debug":   {name: "debug", level: 1, g: true},
	// The default build is already the release build (as in Go): -O3 took
	// 2.7 times as long to compile, made larger executables and ran no
	// faster when measured, so --release names -O2 too. It exists for
	// cargo habits and so that release can move if -O3 starts to pay.
	"release": {name: "release", level: 2},
}

// framePointers reports whether functions keep an rbp chain: with -g, and
// at -O0 and -O1, where it costs nothing measurable.
func (p profile) framePointers() bool { return p.g || p.level <= 1 }

// String names the optimization the way the flags spell it: -O2, -Os, -Og.
func (p profile) String() string {
	s := fmt.Sprintf("-O%d", p.level)
	if p.size {
		s = "-Os"
	}
	if p.g {
		s += " -g"
	}
	if p.unchecked {
		s += " --unchecked"
	}
	return s
}

// levelFlag is the -O flag: 0, 1, 2, 3, s (size) or g (debugging, = 1).
type levelFlag struct {
	set   bool
	level int
	size  bool
}

func (f *levelFlag) String() string {
	if f == nil || !f.set {
		return ""
	}
	if f.size {
		return "s"
	}
	return fmt.Sprint(f.level)
}

func (f *levelFlag) Set(s string) error {
	f.set, f.size = true, false
	switch s {
	case "0", "1", "2", "3":
		f.level = int(s[0] - '0')
	case "g":
		f.level = 1
	case "s", "z":
		f.level, f.size = 2, true
	default:
		return fmt.Errorf("unknown optimization level %q (0, 1, 2, 3, s or g)", s)
	}
	return nil
}

// gccArgs rewrites gcc's attached spellings, which Go's flag package would
// read as flags named "O2" or "Os", into -O=2 and -O=s. "-O 2" and "-O=2"
// pass through unchanged. Arguments after the source file (a program's
// own arguments under bic run) are left alone. fs says which flags take
// their value from the next argument (every flag that isn't a bool).
func gccArgs(fs *flag.FlagSet, args []string) []string {
	out := make([]string, 0, len(args))
	for i := 0; i < len(args); i++ {
		a := args[i]
		if a == "--" || !strings.HasPrefix(a, "-") {
			return append(out, args[i:]...)
		}
		if len(a) == 3 && a[:2] == "-O" && strings.ContainsRune("0123sgz", rune(a[2])) {
			a = "-O=" + a[2:]
		}
		out = append(out, a)
		if name := strings.TrimLeft(a, "-"); !strings.Contains(name, "=") && takesValue(fs, name) && i+1 < len(args) {
			i++
			out = append(out, args[i]) // the flag's value
		}
	}
	return out
}

// pickProfile combines the named profile with the flags that adjust it.
func pickProfile(debug, release bool, o levelFlag, g, unchecked bool) (profile, error) {
	p := profiles["default"]
	switch {
	case debug && release:
		return p, fmt.Errorf("--debug and --release are different profiles; pick one")
	case debug:
		p = profiles["debug"]
	case release:
		p = profiles["release"]
	}
	if o.set {
		p.level, p.size = o.level, o.size
	}
	p.g = p.g || g
	p.unchecked = unchecked
	return p, nil
}

// takesValue reports whether the named flag reads its value from the next
// argument: any flag but a boolean one (-o, -O, --target, --arch, ...).
func takesValue(fs *flag.FlagSet, name string) bool {
	f := fs.Lookup(name)
	if f == nil {
		return false
	}
	b, ok := f.Value.(interface{ IsBoolFlag() bool })
	return !ok || !b.IsBoolFlag()
}
