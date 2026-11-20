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
  bic build [flags] file.bi     compile to a native executable
  bic run   [flags] file.bi [args...]   compile and run
  bic check [flags] file.bi     type-check only
  bic ir    [flags] file.bi     print the (optimized) IR
  bic shader [-o dir] [--entry fn] file.bi   write each shader stage as a
                                shader package (.bishader, for gfx.loadShader) and
                                as SPIR-V (.spv), MSL (.metal) and HLSL (.hlsl), with
                                DXBC (.dxbc) on Windows and a .metallib on macOS
  bic fmt   [-w|-l|--check] [paths...]   format source (stdin without paths)
  bic bindgen [flags] header.h   write Bismuth declarations for a C header
  bic lsp                       run the language server (bils) on stdio
  bic install | uninstall | upgrade   put the toolchain on PATH, update it, remove it
                                (bic install --help)
  bic version                   this bic's version and the installed one's

flags:
  -o path      output file (default: file name without .bi, plus .exe for Windows)
  --debug      debug profile: -Og -g (no inlining, frame pointers, all checks)
  --release    release profile, the same as the default: -O2 with all checks
  -O0 .. -O3   optimization level (also -O 2); -O0 compiles fastest
  -Os          optimize for size; -Og: for debugging (the same as -O1)
  -g           debug information (DWARF; a .pdb beside Windows executables)
               and frame pointers
  --target os  linux, windows or macos (default: this machine's)
  --arch cpu   amd64 (x86-64) or arm64 (AArch64, Linux only so far); the
               default is arm64 on arm64 Linux and amd64 elsewhere
  --unchecked  drop bounds/overflow/division checks (best-case C speed)
  --interp     run with the IR interpreter instead of native code
  --no-lint    silence naming-convention warnings
  --gui        Windows: a GUI program, started without a console window

packaging (Windows and macOS; docs/tooling.md):
  --app             macOS: write Name.app (Info.plist, icon, signature);
                    Windows: the same as --gui
  --icon file       the program's icon, a PNG (1024x1024 is best) or .ico
  --app-name name   the name in Info.plist and Windows version information
  --app-id id       macOS bundle identifier, such as com.example.app
  --app-version v   the version, such as 1.2.3 (default 1.0)
  --company name    Windows: CompanyName in the version information
  --copyright text  the copyright notice
  --manifest file   Windows: embed this manifest instead of the default
  --sign-identity id  macOS, on a Mac: sign with codesign and the hardened
                    runtime ("Developer ID Application: ...") for notarization

Executables are ELF on Linux, PE on Windows and Mach-O on macOS. Windows
and macOS executables are x86-64 (Apple Silicon Macs run them through
Rosetta 2). Linux ones are x86-64 or arm64; the arm64 backend is new and
compiles most but not all programs: run uses the interpreter for the rest,
and wherever this machine can't run the target's code.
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
	case "install", "uninstall", "upgrade":
		os.Exit(installMain(cmd, os.Args[2:]))
	case "bindgen":
		os.Exit(bindgenMain(os.Args[2:]))
	}
	fs := flag.NewFlagSet(cmd, flag.ExitOnError)
	out := fs.String("o", "", "output file")
	var olevel levelFlag
	fs.Var(&olevel, "O", "optimization level: 0-3, s or g")
	debug := fs.Bool("debug", false, "debug profile")
	release := fs.Bool("release", false, "release profile")
	g := fs.Bool("g", false, "frame pointers and debug information")
	targetFlag := fs.String("target", "", "target OS")
	archFlag := fs.String("arch", "", "target architecture")
	unchecked := fs.Bool("unchecked", false, "remove runtime checks")
	interp := fs.Bool("interp", false, "use the IR interpreter")
	noLint := fs.Bool("no-lint", false, "no naming warnings")
	gui := fs.Bool("gui", false, "Windows: GUI subsystem, no console window")
	app := addAppFlags(fs)
	entry := fs.String("entry", "", "bic shader: only this stage function")
	switch cmd {
	case "version", "--version", "-v":
		printVersion()
		fmt.Printf("profiles: default %v, --debug %v, --release %v\n", profiles["default"], profiles["debug"], profiles["release"])
		return
	case "help", "-h", "--help":
		fmt.Print(usage)
		return
	}
	fs.Parse(gccArgs(fs, os.Args[2:]))
	args := fs.Args()
	if len(args) < 1 {
		fmt.Fprint(os.Stderr, usage)
		os.Exit(2)
	}
	prof, err := pickProfile(*debug, *release, olevel, *g, *unchecked)
	if err != nil {
		fmt.Fprintln(os.Stderr, "bic:", err)
		os.Exit(2)
	}
	target, err := parseTarget(*targetFlag)
	if err != nil {
		fmt.Fprintln(os.Stderr, "bic:", err)
		os.Exit(2)
	}
	arch, err := parseArch(*archFlag, target)
	if err != nil {
		fmt.Fprintln(os.Stderr, "bic:", err)
		os.Exit(2)
	}
	if err := app.check(cmd, target); err != nil {
		fmt.Fprintln(os.Stderr, "bic:", err)
		os.Exit(2)
	}
	if *app.app && target == "windows" {
		*gui = true
	}
	file := args[0]
	tty := isTTY()

	// The interpreter models Linux's libc, so it runs the Linux build of std.
	interpret := cmd == "run" && (*interp || !canRun(target, arch))
	if interpret && !*interp && tty {
		fmt.Fprintf(os.Stderr, "bic: %s/%s can't run %s %s code; interpreting %s\n", runtime.GOOS, runtime.GOARCH, targetName(target), archName(arch), file)
	}
	stdOS := target
	if interpret {
		stdOS = "linux"
	}

	// (and C headers are read as on Linux, to match it)
	cfg := &compiler.Config{NoLint: *noLint, NoChecks: prof.unchecked, Target: stdOS, Debug: prof.g}
	// precompiled D3D and Metal shader binaries where this host can make them (#68)
	if cmd == "build" || cmd == "run" || cmd == "shader" {
		cfg.Precompile = precompileHook(stdOS, cmd == "shader")
	}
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
	if cmd == "shader" {
		os.Exit(shaderMain(res, *out, *entry))
	}
	m := res.Module
	if prof.level > 0 {
		if err := optimize(m, prof); err != nil {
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
		if err := writeExe(m, exe, prof, target, arch, *gui, app); err != nil {
			if unsupported(err) {
				// the arm64 backend doesn't cover this program yet
				if tty {
					fmt.Fprintf(os.Stderr, "bic: %v; interpreting %s\n", err, file)
				}
				os.Exit(runInterp(m))
			}
			fmt.Fprintf(os.Stderr, "codegen: %v\n", err)
			os.Exit(1)
		}
		if target == "windows" && runtime.GOOS == "windows" {
			if miss := missingDLLs(exe, []string{filepath.Dir(file)}, os.Getenv); len(miss) > 0 {
				fmt.Fprintf(os.Stderr, "bic: %s needs %s, which isn't beside %s or on PATH\n", filepath.Base(file), strings.Join(miss, ", "), filepath.Base(file))
				fmt.Fprint(os.Stderr, dllHelp(miss, file, file))
				os.Exit(1)
			}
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
		if *app.app && target == "darwin" {
			exe = app.bundlePath(exe, file)
		} else if exe == "" {
			exe = exeName(file, target)
		}
		if err := writeExe(m, exe, prof, target, arch, *gui, app); err != nil {
			fmt.Fprintf(os.Stderr, "codegen: %v\n", err)
			if unsupported(err) {
				fmt.Fprintln(os.Stderr, "bic: build with --arch amd64 for an x86-64 executable, or use bic run, which interprets it")
			}
			os.Exit(1)
		}
		// built, but Windows would stop it at start with a dialog: said here instead
		if target == "windows" && runtime.GOOS == "windows" {
			if miss := missingDLLs(exe, nil, os.Getenv); len(miss) > 0 {
				fmt.Fprintf(os.Stderr, "bic: note: %s needs %s to start, and it isn't beside it or on PATH\n", filepath.Base(exe), strings.Join(miss, ", "))
				fmt.Fprint(os.Stderr, dllHelp(miss, exe, file))
			}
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

// parseArch names the target architecture as Go does: amd64 or arm64.
// The default is arm64 on arm64 Linux (the only arm64 target so far) and
// amd64 everywhere else.
func parseArch(s, target string) (string, error) {
	switch strings.ToLower(s) {
	case "":
		if runtime.GOOS == "linux" && runtime.GOARCH == "arm64" && target == "linux" {
			return "arm64", nil
		}
		return "amd64", nil
	case "amd64", "x86-64", "x86_64", "x64":
		return "amd64", nil
	case "arm64", "aarch64":
		if target != "linux" {
			return "", fmt.Errorf("--arch arm64 builds Linux executables only so far (not %s)", targetName(target))
		}
		return "arm64", nil
	}
	return "", fmt.Errorf("unknown architecture %q (amd64 or arm64)", s)
}

func archName(a string) string {
	if a == "arm64" {
		return "arm64"
	}
	return "x86-64"
}

// canRun reports whether this machine runs the target's executables: the
// same OS and architecture, or x86-64 macOS code on Apple Silicon through
// Rosetta 2.
func canRun(target, arch string) bool {
	if runtime.GOOS != target {
		return false
	}
	return runtime.GOARCH == arch || (target == "darwin" && arch == "amd64" && runtime.GOARCH == "arm64")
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
