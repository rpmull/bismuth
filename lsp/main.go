package lsp

import (
	"flag"
	"fmt"
	"io"
	"os"
	"time"
)

// Main runs the server on stdio with command-line flags; it returns the
// process exit code. Both bils and `bic lsp` call it.
func Main(args []string) int {
	fs := flag.NewFlagSet("bils", flag.ContinueOnError)
	version := fs.Bool("version", false, "print the version and exit")
	logPath := fs.String("log", "", "append server logs to this file (\"-\" for stderr)")
	delay := fs.Duration("delay", 250*time.Millisecond, "diagnostics delay after an edit")
	fs.Bool("stdio", true, "serve on stdin/stdout (the default; accepted for editor compatibility)")
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if *version {
		fmt.Println("bils", Version)
		return 0
	}
	var log io.Writer = io.Discard
	switch *logPath {
	case "":
	case "-":
		log = os.Stderr
	default:
		f, err := os.OpenFile(*logPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644)
		if err != nil {
			fmt.Fprintln(os.Stderr, "bils:", err)
			return 1
		}
		defer f.Close()
		log = f
	}
	s := NewServer(os.Stdin, os.Stdout, Options{Delay: *delay, Log: log})
	if err := s.Run(); err != nil {
		fmt.Fprintln(os.Stderr, "bils:", err)
		return 1
	}
	return 0
}
