package main

import (
	"flag"
	"reflect"
	"testing"
)

func TestGccArgs(t *testing.T) {
	fs := flag.NewFlagSet("build", flag.ContinueOnError)
	fs.String("o", "", "")
	fs.Var(new(levelFlag), "O", "")
	fs.String("target", "", "")
	fs.String("arch", "", "")
	fs.Bool("g", false, "")
	fs.Bool("debug", false, "")
	for _, c := range []struct{ in, want []string }{
		{[]string{"-O3", "f.bi"}, []string{"-O=3", "f.bi"}},
		{[]string{"-Os", "-g", "f.bi"}, []string{"-O=s", "-g", "f.bi"}},
		{[]string{"-O", "2", "f.bi"}, []string{"-O", "2", "f.bi"}},
		{[]string{"-o", "out", "-O0", "f.bi"}, []string{"-o", "out", "-O=0", "f.bi"}},
		{[]string{"--target", "windows", "-Og", "f.bi"}, []string{"--target", "windows", "-O=g", "f.bi"}},
		// a value flag added later (--arch) is known from the flag set
		{[]string{"--arch", "arm64", "-Os", "f.bi"}, []string{"--arch", "arm64", "-O=s", "f.bi"}},
		{[]string{"--arch=arm64", "-O3", "f.bi"}, []string{"--arch=arm64", "-O=3", "f.bi"}},
		{[]string{"--debug", "-g", "-Os", "f.bi"}, []string{"--debug", "-g", "-O=s", "f.bi"}},
		// a program's own arguments after the file stay as they are
		{[]string{"f.bi", "-O3"}, []string{"f.bi", "-O3"}},
	} {
		if got := gccArgs(fs, c.in); !reflect.DeepEqual(got, c.want) {
			t.Errorf("gccArgs(%q) = %q, want %q", c.in, got, c.want)
		}
	}
}

func parseProfile(args ...string) (profile, error) {
	fs := flag.NewFlagSet("build", flag.ContinueOnError)
	var o levelFlag
	fs.Var(&o, "O", "")
	debug := fs.Bool("debug", false, "")
	release := fs.Bool("release", false, "")
	g := fs.Bool("g", false, "")
	unchecked := fs.Bool("unchecked", false, "")
	fs.String("o", "", "")
	if err := fs.Parse(gccArgs(fs, args)); err != nil {
		return profile{}, err
	}
	return pickProfile(*debug, *release, o, *g, *unchecked)
}

func TestProfiles(t *testing.T) {
	for _, c := range []struct {
		args []string
		want string
		fp   bool
	}{
		{nil, "-O2", false},
		{[]string{"--release"}, "-O2", false},
		{[]string{"--debug"}, "-O1 -g", true},
		{[]string{"-O0"}, "-O0", true},
		{[]string{"-Og"}, "-O1", true},
		{[]string{"-O", "1"}, "-O1", true},
		{[]string{"-O=3", "-g"}, "-O3 -g", true},
		{[]string{"-Os"}, "-Os", false},
		{[]string{"--release", "--unchecked"}, "-O2 --unchecked", false},
		{[]string{"--release", "-O3"}, "-O3", false},
		{[]string{"--debug", "-O2"}, "-O2 -g", true}, // the level overrides the profile's
		{[]string{"-O3", "-O0"}, "-O0", true},        // the last -O wins, as in gcc
	} {
		p, err := parseProfile(append(c.args, "f.bi")...)
		if err != nil {
			t.Errorf("%q: %v", c.args, err)
			continue
		}
		if p.String() != c.want || p.framePointers() != c.fp {
			t.Errorf("%q: got %v (frame pointers %v), want %s (%v)", c.args, p, p.framePointers(), c.want, c.fp)
		}
	}
	for _, bad := range [][]string{{"--debug", "--release"}, {"-O4"}, {"-O", "fast"}} {
		if _, err := parseProfile(append(bad, "f.bi")...); err == nil {
			t.Errorf("%q: no error", bad)
		}
	}
}
