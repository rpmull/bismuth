package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"

	"git.philab.io/ryan/bismuth/compiler"
	"git.philab.io/ryan/bismuth/format"
)

const fmtUsage = `usage: bic fmt [flags] [path ...]

Formats Bismuth source: indentation by nesting, continuation lines, trailing
whitespace and blank lines. Spacing inside lines is kept. Directories are
searched for .bi files. Without paths, formats stdin to stdout.

flags:
  -w        write the result back to each file
  -l        list files whose formatting differs
  --check   like -l, and exit with status 1 if any file differs
  --fix     first rewrite old syntax: function bodies after -> become
            fn f() : T { ... }, fn f() : T unsafe { ... } and { expr },
            and Rc<T> becomes Shared<T>
  --tabs    indent with tabs
  --indent  spaces per level (default 4)
`

func fmtMain(args []string) int {
	fl := flag.NewFlagSet("fmt", flag.ContinueOnError)
	fl.Usage = func() { fmt.Fprint(os.Stderr, fmtUsage) }
	write := fl.Bool("w", false, "write files")
	list := fl.Bool("l", false, "list differing files")
	check := fl.Bool("check", false, "fail if any file differs")
	tabs := fl.Bool("tabs", false, "indent with tabs")
	indent := fl.Int("indent", 4, "spaces per level")
	fix := fl.Bool("fix", false, "rewrite old syntax first")
	if err := fl.Parse(args); err != nil {
		return 2
	}
	opt := format.Options{TabSize: *indent, UseTabs: *tabs}
	if fl.NArg() == 0 {
		src, err := io.ReadAll(os.Stdin)
		if err != nil {
			fmt.Fprintln(os.Stderr, "bic fmt:", err)
			return 1
		}
		in := string(src)
		if *fix {
			if in, _, err = compiler.FixArrows("<stdin>", in); err != nil {
				fmt.Fprintln(os.Stderr, "bic fmt:", err)
				return 1
			}
			in, _ = compiler.FixRenames("<stdin>", in)
		}
		out, err := format.Format(in, opt)
		if err != nil {
			fmtErr("<stdin>", err)
			return 1
		}
		if *check || *list {
			if out != string(src) {
				fmt.Println("<stdin>")
				if *check {
					return 1
				}
			}
			return 0
		}
		os.Stdout.WriteString(out)
		return 0
	}
	var files []string
	for _, p := range fl.Args() {
		st, err := os.Stat(p)
		if err != nil {
			fmt.Fprintln(os.Stderr, "bic fmt:", err)
			return 1
		}
		if !st.IsDir() {
			files = append(files, p)
			continue
		}
		filepath.WalkDir(p, func(path string, d fs.DirEntry, err error) error {
			if err != nil {
				return nil
			}
			if d.IsDir() && path != p && strings.HasPrefix(d.Name(), ".") {
				return filepath.SkipDir
			}
			if !d.IsDir() && strings.HasSuffix(path, ".bi") {
				files = append(files, path)
			}
			return nil
		})
	}
	status := 0
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			fmt.Fprintln(os.Stderr, "bic fmt:", err)
			status = 1
			continue
		}
		in := string(b)
		if *fix {
			var n int
			if in, n, err = compiler.FixArrows(f, in); err != nil {
				fmt.Fprintln(os.Stderr, "bic fmt:", err)
				status = 1
				continue
			}
			if n > 0 && *write {
				fmt.Fprintf(os.Stderr, "%s: rewrote %d function body(ies)\n", f, n)
			}
			if in, n = compiler.FixRenames(f, in); n > 0 && *write {
				fmt.Fprintf(os.Stderr, "%s: renamed Rc to Shared %d time(s)\n", f, n)
			}
		}
		out, err := format.Format(in, opt)
		if err != nil {
			fmtErr(f, err)
			status = 1
			continue
		}
		changed := out != string(b)
		switch {
		case *write:
			if changed {
				st, _ := os.Stat(f)
				if err := os.WriteFile(f, []byte(out), st.Mode().Perm()); err != nil {
					fmt.Fprintln(os.Stderr, "bic fmt:", err)
					status = 1
				}
			}
		case *list || *check:
			if changed {
				fmt.Println(f)
				if *check {
					status = 1
				}
			}
		default:
			os.Stdout.WriteString(out)
		}
	}
	return status
}

func fmtErr(name string, err error) {
	var fe *format.Error
	if errors.As(err, &fe) {
		fmt.Fprintf(os.Stderr, "%s:%d: %s\n", name, fe.Line, fe.Msg)
		return
	}
	fmt.Fprintf(os.Stderr, "%s: %v\n", name, err)
}
