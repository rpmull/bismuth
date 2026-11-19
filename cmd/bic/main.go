// Command bic is the Bismuth compiler.
package main

import (
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"

	"git.philab.io/ryan/bismuth/compiler"
	"git.philab.io/ryan/bismuth/lsp"
	"git.philab.io/ryan/bismuth/std"
)

const usage = `bic — the Bismuth compiler

usage:
  bic build [flags] file.bi     compile to a native x86-64 executable
  bic run   [flags] file.bi [args...]   compile and run
  bic check [flags] file.bi     type-check only
  bic ir    [flags] file.bi     print the (optimized) IR
  bic fmt   [-w|-l|--check] [paths...]   format source (stdin without paths)
  bic bindgen [flags] header.h   write Bismuth declarations for a C header
  bic lsp                       run the language server (bils) on stdio
  bic version

flags:
  -o path      output file (default: file name without .bi, plus .exe for Windows)
  -O n         optimization level 0-3 (default 2)
  --target os  linux, windows or macos (default: this machine's)
  --unchecked  drop bounds/overflow/division checks (best-case C speed)
  --interp     run with the IR interpreter instead of native code
  --no-lint    silence naming-convention warnings

Executables are x86-64: ELF on Linux, PE on Windows, Mach-O on macOS (which
Apple Silicon Macs run through Rosetta 2). Where this machine can't run
the target's code (an arm64 Linux host, say), run uses the interpreter.
`

var version = "0.1.0"

func main() {
	if len(os.Args) < 2 {
		fmt.Fprint(os.Stderr, usage)
		os.Exit(2)
	}
	cmd := os.Args[1]
	switch cmd {
	case "fmt":
		os.Exit(fmtMain(os.Args[2:]))
	case "lsp":
		os.Exit(lsp.Main(os.Args[2:]))
	case "bindgen":
		os.Exit(bindgenMain(os.Args[2:]))
	}
	fs := flag.NewFlagSet(cmd, flag.ExitOnError)
	out := fs.String("o", "", "output file")
	olevel := fs.Int("O", 2, "optimization level")
	targetFlag := fs.String("target", "", "target OS")
	unchecked := fs.Bool("unchecked", false, "remove runtime checks")
	interp := fs.Bool("interp", false, "use the IR interpreter")
	noLint := fs.Bool("no-lint", false, "no naming warnings")
	switch cmd {
	case "version", "--version", "-v":
		fmt.Println("bic", version)
		return
	case "help", "-h", "--help":
		fmt.Print(usage)
		return
	}
	fs.Parse(os.Args[2:])
	args := fs.Args()
	if len(args) < 1 {
		fmt.Fprint(os.Stderr, usage)
		os.Exit(2)
	}
	target, err := parseTarget(*targetFlag)
	if err != nil {
		fmt.Fprintln(os.Stderr, "bic:", err)
		os.Exit(2)
	}
	file := args[0]
	tty := isTTY()

	// The interpreter models Linux's libc, so it runs the Linux build of std.
	interpret := cmd == "run" && (*interp || !canRun(target))
	if interpret && !*interp && tty {
		fmt.Fprintf(os.Stderr, "bic: %s/%s can't run %s x86-64 code; interpreting %s\n", runtime.GOOS, runtime.GOARCH, targetName(target), file)
	}
	stdOS := target
	if interpret {
		stdOS = "linux"
	}

	cfg := &compiler.Config{NoLint: *noLint, NoChecks: *unchecked, Target: target}
	res := compiler.CompileFile(file, std.Source{OS: stdOS}, cfg)
	if msg := compiler.FormatDiags(res.Diags, tty); msg != "" {
		fmt.Fprint(os.Stderr, msg)
	}
	if res.Diags.HasErrors() {
		fmt.Fprintf(os.Stderr, "%d error(s)\n", res.Diags.ErrorCount())
		os.Exit(1)
	}
	if cmd == "check" {
		return
	}
	m := res.Module
	if *olevel > 0 {
		if err := optimize(m, *olevel); err != nil {
			fmt.Fprintf(os.Stderr, "optimizer: %v\n", err)
			os.Exit(1)
		}
	}
	switch cmd {
	case "ir":
		fmt.Print(m.String())
		return
	case "run":
		if interpret {
			os.Exit(runInterp(m))
		}
		exe := *out
		if exe == "" {
			dir, _ := os.MkdirTemp("", "bic-run")
			defer os.RemoveAll(dir)
			exe = filepath.Join(dir, exeName(file, target))
		}
		if err := writeExe(m, exe, *olevel, target); err != nil {
			fmt.Fprintf(os.Stderr, "codegen: %v\n", err)
			os.Exit(1)
		}
		c := exec.Command(exe, args[1:]...)
		c.Stdin, c.Stdout, c.Stderr = os.Stdin, os.Stdout, os.Stderr
		c.Env = libSearchEnv(os.Environ(), filepath.Dir(file))
		if err := c.Run(); err != nil {
			if ee, ok := err.(*exec.ExitError); ok {
				os.Exit(ee.ExitCode())
			}
			fmt.Fprintln(os.Stderr, err)
			if target == "darwin" && runtime.GOARCH == "arm64" {
				fmt.Fprintln(os.Stderr, "bic: Apple Silicon runs x86-64 programs through Rosetta 2: softwareupdate --install-rosetta")
			}
			os.Exit(1)
		}
	case "build":
		exe := *out
		if exe == "" {
			exe = exeName(file, target)
		}
		if err := writeExe(m, exe, *olevel, target); err != nil {
			fmt.Fprintf(os.Stderr, "codegen: %v\n", err)
			os.Exit(1)
		}
	default:
		fmt.Fprintf(os.Stderr, "unknown command %q\n%s", cmd, usage)
		os.Exit(2)
	}
}

// parseTarget names the target OS as Go does: linux, windows or darwin.
func parseTarget(s string) (string, error) {
	switch strings.ToLower(s) {
	case "":
		switch runtime.GOOS {
		case "windows", "darwin":
			return runtime.GOOS, nil
		}
		return "linux", nil
	case "linux":
		return "linux", nil
	case "windows", "win":
		return "windows", nil
	case "macos", "darwin", "mac":
		return "darwin", nil
	}
	return "", fmt.Errorf("unknown target %q (linux, windows or macos)", s)
}

func targetName(t string) string {
	switch t {
	case "darwin":
		return "macOS"
	case "windows":
		return "Windows"
	}
	return "Linux"
}

// canRun reports whether this machine runs the target's x86-64 executables:
// the same OS on x86-64, or macOS on Apple Silicon through Rosetta 2.
func canRun(target string) bool {
	if runtime.GOOS != target {
		return false
	}
	return runtime.GOARCH == "amd64" || (target == "darwin" && runtime.GOARCH == "arm64")
}

func exeName(file, target string) string {
	n := strings.TrimSuffix(filepath.Base(file), ".bi")
	if target == "windows" {
		n += ".exe"
	}
	return n
}

// libSearchEnv puts the program's directory on the dynamic loader's search
// path, so `bic run` finds a library linked by name (@link("gfx")) beside
// the source, as a built executable finds it beside itself.
func libSearchEnv(env []string, dir string) []string {
	abs, err := filepath.Abs(dir)
	if err != nil {
		return env
	}
	key := "LD_LIBRARY_PATH"
	switch runtime.GOOS {
	case "windows":
		key = "PATH"
	case "darwin":
		key = "DYLD_LIBRARY_PATH"
	}
	for i, kv := range env {
		if k, v, ok := strings.Cut(kv, "="); ok && strings.EqualFold(k, key) {
			env[i] = k + "=" + abs + string(os.PathListSeparator) + v
			return env
		}
	}
	return append(env, key+"="+abs)
}

func isTTY() bool {
	fi, err := os.Stderr.Stat()
	return err == nil && fi.Mode()&os.ModeCharDevice != 0
}
