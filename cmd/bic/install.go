package main

import (
	"flag"
	"fmt"
	"os"
	"path/filepath"

	"git.philab.io/ryan/bismuth/install"
)

const installUsage = `usage:
  bic install   [flags]   install this bic (and bils beside it), or update in place
  bic uninstall [flags]   remove the installed toolchain, its PATH entry and file type
  bic upgrade   [flags] [--version V] [--force]
                          install the latest release (or V) from
                          https://git.philab.io/ryan/bismuth/releases

flags:
  --system           machine-wide: /usr/local/bin, or %ProgramFiles%\Bismuth\bin (needs root/admin)
  --prefix dir       install into dir/bin instead
  --no-modify-path   leave PATH and shell profiles alone
  --no-register      leave .bi file types alone
  --registry-root k  Windows: use HKCU\k\Environment and HKCU\k\Classes instead of the
                     real keys, and broadcast nothing (for tests)

By default bic goes in ~/.local/bin on Linux and macOS, and in
%LOCALAPPDATA%\Programs\Bismuth\bin on Windows.
`

func installMain(cmd string, args []string) int {
	fs := flag.NewFlagSet(cmd, flag.ContinueOnError)
	fs.Usage = func() { fmt.Fprint(os.Stderr, installUsage) }
	var o install.Options
	fs.BoolVar(&o.System, "system", false, "")
	fs.StringVar(&o.Prefix, "prefix", "", "")
	fs.BoolVar(&o.NoModifyPath, "no-modify-path", false, "")
	fs.BoolVar(&o.NoRegister, "no-register", false, "")
	fs.StringVar(&o.RegistryRoot, "registry-root", "", "")
	want := ""
	force := false
	if cmd == "upgrade" {
		fs.StringVar(&want, "version", "", "")
		fs.BoolVar(&force, "force", false, "")
	}
	if err := fs.Parse(args); err == flag.ErrHelp {
		return 0
	} else if err != nil {
		return 2
	}
	if fs.NArg() > 0 {
		fmt.Fprintf(os.Stderr, "bic %s: unexpected argument %q\n", cmd, fs.Arg(0))
		return 2
	}
	o.Version = version
	var err error
	switch cmd {
	case "install":
		err = install.Install(o)
	case "uninstall":
		err = install.Uninstall(o)
	case "upgrade":
		var pass []string
		fs.Visit(func(f *flag.Flag) {
			switch f.Name {
			case "version", "force":
			case "prefix", "registry-root":
				pass = append(pass, "--"+f.Name, f.Value.String())
			default:
				pass = append(pass, "--"+f.Name)
			}
		})
		if o.Prefix != "" {
			// the new bic runs in another directory
			if p, perr := filepath.Abs(o.Prefix); perr == nil {
				for i := range pass {
					if pass[i] == "--prefix" {
						pass[i+1] = p
					}
				}
			}
		}
		err = install.Upgrade(install.UpgradeOptions{Options: o, Want: want, Force: force, InstallArgs: pass})
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "bic %s: %v\n", cmd, err)
		return 1
	}
	return 0
}

// printVersion prints this bic's version and, when it differs from the
// running one, the installed toolchain's.
func printVersion() {
	fmt.Println("bic", version)
	l, m := install.Installed()
	if m == nil {
		return
	}
	exe := filepath.Join(l.Bin, l.Exe("bic"))
	fmt.Printf("installed: bic %s in %s\n", m.Version, l.Bin)
	self, err := os.Executable()
	if err != nil {
		return
	}
	si, err1 := os.Stat(self)
	ii, err2 := os.Stat(exe)
	if err1 == nil && err2 == nil && !os.SameFile(si, ii) && m.Version != version {
		fmt.Printf("run `bic install` to install this bic (%s) there\n", version)
	}
}
