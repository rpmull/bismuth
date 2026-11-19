package main

import (
	"debug/pe"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// missingDLLs lists the DLLs a Windows executable imports that the loader
// won't find from where it starts: beside the executable, in dirs, in the
// system directories, the current directory or on PATH. Windows reports
// such a DLL in a dialog box ("gfx.dll was not found"), not on stderr, so
// bic says so first.
func missingDLLs(exe string, dirs []string, getenv func(string) string) []string {
	f, err := pe.Open(exe)
	if err != nil {
		return nil
	}
	defer f.Close()
	syms, err := f.ImportedSymbols()
	if err != nil {
		return nil
	}
	var libs []string
	seen := map[string]bool{}
	for _, s := range syms {
		_, lib, ok := strings.Cut(s, ":")
		if !ok || seen[strings.ToLower(lib)] {
			continue
		}
		seen[strings.ToLower(lib)] = true
		libs = append(libs, lib)
	}
	search := append([]string{filepath.Dir(exe)}, dirs...)
	if root := getenv("SystemRoot"); root != "" {
		search = append(search, filepath.Join(root, "System32"), root)
	}
	if wd, err := os.Getwd(); err == nil {
		search = append(search, wd)
	}
	search = append(search, filepath.SplitList(getenv("PATH"))...)
	var missing []string
	for _, lib := range libs {
		low := strings.ToLower(lib)
		// API sets resolve inside the loader, with no file of their own
		if strings.HasPrefix(low, "api-ms-") || strings.HasPrefix(low, "ext-ms-") {
			continue
		}
		found := false
		for _, d := range search {
			if d == "" {
				continue
			}
			if fi, err := os.Stat(filepath.Join(d, lib)); err == nil && !fi.IsDir() {
				found = true
				break
			}
		}
		if !found {
			missing = append(missing, lib)
		}
	}
	return missing
}

// dllHelp says how to get each missing DLL: from its C source beside the
// program when there is one (examples/particles's gfx.c), else where to put it.
func dllHelp(missing []string, exe, src string) string {
	var b strings.Builder
	srcDir := filepath.Dir(src)
	for _, lib := range missing {
		stem := strings.TrimSuffix(lib, filepath.Ext(lib))
		c := stem + ".c"
		if _, err := os.Stat(filepath.Join(srcDir, c)); err == nil {
			fmt.Fprintf(&b, "bic: build %s from %s beside %s, with `cc -shared -o %s %s` (MinGW or clang) or `cl /LD %s` (Visual Studio), then put it beside %s\n",
				lib, c, filepath.Base(src), lib, c, c, filepath.Base(exe))
		} else {
			fmt.Fprintf(&b, "bic: put %s beside %s, or in a folder on PATH\n", lib, filepath.Base(exe))
		}
	}
	return b.String()
}
