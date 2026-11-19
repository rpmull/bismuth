// Command bic is the Bismuth compiler.
package main

import (
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"git.philab.io/ryan/bismuth/compiler"
	"git.philab.io/ryan/bismuth/lsp"
	"git.philab.io/ryan/bismuth/std"
)

const usage = `bic — the Bismuth compiler

usage:
  bic build [flags] file.bi     compile to a native executable
  bic run   [flags] file.bi [args...]   compile and run
  bic check file.bi             type-check only
  bic ir    [flags] file.bi     print the (optimized) IR
  bic fmt   [-w|-l|--check] [paths...]   format source (stdin without paths)
  bic lsp                       run the language server (bils) on stdio
  bic version

flags:
  -o path      output file (default: file name without .bi)
  -O n         optimization level 0-3 (default 2)
  --unchecked  drop bounds/overflow/division checks (best-case C speed)
  --interp     run with the IR interpreter instead of native code
  --no-lint    silence naming-convention warnings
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
	}
	fs := flag.NewFlagSet(cmd, flag.ExitOnError)
	out := fs.String("o", "", "output file")
	olevel := fs.Int("O", 2, "optimization level")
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
	file := args[0]
	cfg := &compiler.Config{NoLint: *noLint, NoChecks: *unchecked}
	res := compiler.CompileFile(file, std.Source{}, cfg)
	tty := isTTY()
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
		if *interp {
			os.Exit(runInterp(m))
		}
		exe := *out
		if exe == "" {
			dir, _ := os.MkdirTemp("", "bic-run")
			defer os.RemoveAll(dir)
			exe = filepath.Join(dir, strings.TrimSuffix(filepath.Base(file), ".bi"))
		}
		if err := writeExe(m, exe, *olevel); err != nil {
			fmt.Fprintf(os.Stderr, "codegen: %v\n", err)
			os.Exit(1)
		}
		c := exec.Command(exe, args[1:]...)
		c.Stdin, c.Stdout, c.Stderr = os.Stdin, os.Stdout, os.Stderr
		if err := c.Run(); err != nil {
			if ee, ok := err.(*exec.ExitError); ok {
				os.Exit(ee.ExitCode())
			}
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	case "build":
		exe := *out
		if exe == "" {
			exe = strings.TrimSuffix(filepath.Base(file), ".bi")
		}
		if err := writeExe(m, exe, *olevel); err != nil {
			fmt.Fprintf(os.Stderr, "codegen: %v\n", err)
			os.Exit(1)
		}
	default:
		fmt.Fprintf(os.Stderr, "unknown command %q\n%s", cmd, usage)
		os.Exit(2)
	}
}

func isTTY() bool {
	fi, err := os.Stderr.Stat()
	return err == nil && fi.Mode()&os.ModeCharDevice != 0
}
