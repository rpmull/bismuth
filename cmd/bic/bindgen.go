package main

import (
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"git.philab.io/ryan/bismuth/compiler"
)

const bindgenUsage = `usage: bic bindgen [flags] header.h

Writes Bismuth declarations for a C header's functions, structs, enums and
constants (extern c fn, struct, type, const), to check in and import as
an ordinary module: building with them needs no C compiler. Generating
does: it runs the C preprocessor ($CC, else cc).

The bindings are generated for Linux, Windows and macOS. When they are the
same on all three, they go to one file; when they differ (a header that
uses long, which is 4 bytes on Windows, or #ifdef _WIN32), each target gets
its own file beside -o's (gfx_linux.bi, gfx_windows.bi, gfx_darwin.bi),
which import gfx picks by target.

flags:
  -o file      output file (default: stdout)
  --lib name   the library the functions come from, without prefix or
               extension (default: the header's name: gfx.h → "gfx", which
               links libgfx.so, gfx.dll or libgfx.dylib)
  --target os  generate for one target only: linux, windows or macos
  -I dir       add an include directory (repeatable)
  --cc path    the C compiler to preprocess with
`

type multiFlag []string

func (m *multiFlag) String() string     { return strings.Join(*m, ",") }
func (m *multiFlag) Set(v string) error { *m = append(*m, v); return nil }

func bindgenMain(args []string) int {
	fl := flag.NewFlagSet("bindgen", flag.ContinueOnError)
	fl.Usage = func() { fmt.Fprint(os.Stderr, bindgenUsage) }
	out := fl.String("o", "", "output file")
	lib := fl.String("lib", "", "library name")
	target := fl.String("target", "", "one target")
	cc := fl.String("cc", "", "C compiler")
	var incs multiFlag
	fl.Var(&incs, "I", "include directory")
	// flags may come before or after the header
	var pos []string
	for {
		if err := fl.Parse(args); err != nil {
			return 2
		}
		if fl.NArg() == 0 {
			break
		}
		pos = append(pos, fl.Arg(0))
		args = fl.Args()[1:]
	}
	if len(pos) != 1 {
		fl.Usage()
		return 2
	}
	header := pos[0]
	targets := []string{"linux", "windows", "darwin"}
	if *target != "" {
		t, err := parseTarget(*target)
		if err != nil {
			fmt.Fprintln(os.Stderr, "bic bindgen:", err)
			return 2
		}
		targets = []string{t}
	}
	cmdline := "bic bindgen"
	if *lib != "" {
		cmdline += " --lib " + *lib
	}
	if *target != "" {
		cmdline += " --target " + *target
	}
	for _, i := range incs {
		cmdline += " -I " + filepath.ToSlash(i)
	}
	cmdline += " " + filepath.ToSlash(header)
	if *out != "" {
		cmdline += " -o " + filepath.ToSlash(*out)
	}

	texts := map[string]string{}
	bodies := map[string]string{}
	var notes []string
	for _, t := range targets {
		src, ns, err := compiler.Bindgen(compiler.BindgenOptions{
			CHeaderOptions: compiler.CHeaderOptions{CC: *cc, Includes: incs, Target: t},
			Header:         header,
			Lib:            *lib,
			Command:        cmdline,
		})
		if err != nil {
			fmt.Fprintf(os.Stderr, "bic bindgen: %s for %s: %v\n", header, targetName(t), err)
			if len(targets) > 1 && !strings.Contains(err.Error(), "C compiler") {
				fmt.Fprintln(os.Stderr, "  (--target picks one target, for headers that only preprocess for some)")
			}
			return 1
		}
		texts[t] = src
		bodies[t] = bindingBody(src)
		if len(notes) == 0 {
			notes = ns
		}
	}
	same := true
	for _, t := range targets[1:] {
		if bodies[t] != bodies[targets[0]] {
			same = false
		}
	}
	for _, n := range notes {
		fmt.Fprintln(os.Stderr, "bic bindgen: note:", n)
	}
	if same {
		src := texts[targets[0]]
		if len(targets) > 1 {
			src = compiler.BindgenHeader(compiler.BindgenOptions{Header: header, Command: cmdline}, *lib, targets) + bodies[targets[0]]
		}
		if *out == "" {
			fmt.Print(src)
			return 0
		}
		return writeOut(*out, src)
	}
	if *out == "" {
		fmt.Fprintln(os.Stderr, "bic bindgen: the bindings differ between targets; give -o so each target gets its own file, or pick one with --target")
		return 1
	}
	base := strings.TrimSuffix(*out, ".bi")
	for _, t := range targets {
		if rc := writeOut(base+"_"+t+".bi", texts[t]); rc != 0 {
			return rc
		}
	}
	fmt.Fprintf(os.Stderr, "bic bindgen: the declarations differ between targets, so each has its own file: %s_{linux,windows,darwin}.bi (import %s picks the target's)\n",
		filepath.ToSlash(base), filepath.Base(base))
	return 0
}

// bindingBody is the generated text after its header comment, which names
// the target.
func bindingBody(src string) string {
	if i := strings.Index(src, "\n\n"); i >= 0 {
		return src[i+1:]
	}
	return src
}

func writeOut(path, src string) int {
	if err := os.WriteFile(path, []byte(src), 0644); err != nil {
		fmt.Fprintln(os.Stderr, "bic bindgen:", err)
		return 1
	}
	return 0
}
