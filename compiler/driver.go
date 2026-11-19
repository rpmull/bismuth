package compiler

import (
	"fmt"
	"os"
	"sort"
	"strings"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// Result of the frontend: diagnostics and (if no errors) the IR module.
type Result struct {
	Diags  *Diags
	Module *ir.Module
	Checker *Checker
}

// CompileFile runs the frontend (parse, check, lower) on a .bi file.
func CompileFile(path string, std StdSource, cfg *Config) *Result {
	d := &Diags{}
	r := &Result{Diags: d}
	src, err := os.ReadFile(path)
	if err != nil {
		d.Errorf(Pos{File: path}, "%v", err)
		return r
	}
	c := NewChecker(d, std, cfg)
	r.Checker = c
	c.LoadMain(path, string(src))
	if d.HasErrors() {
		return r
	}
	c.CheckAll()
	if d.HasErrors() {
		return r
	}
	c.CheckShaders()
	if d.HasErrors() {
		return r
	}
	L := NewLower(c, d)
	if cfg != nil && cfg.NoChecks {
		L.Checks = false
	}
	if cfg != nil && cfg.Debug {
		L.Debug = true
	}
	m := L.LowerModule()
	if d.HasErrors() {
		return r
	}
	if err := m.Verify(); err != nil {
		d.Errorf(Pos{File: path}, "internal compiler error: %v", err)
		return r
	}
	r.Module = m
	return r
}

// FormatDiags renders diagnostics, errors first by position.
func FormatDiags(d *Diags, color bool) string {
	list := append([]Diag(nil), d.List...)
	sort.SliceStable(list, func(i, j int) bool {
		if list[i].Pos.File != list[j].Pos.File {
			return list[i].Pos.File < list[j].Pos.File
		}
		if list[i].Pos.Line != list[j].Pos.Line {
			return list[i].Pos.Line < list[j].Pos.Line
		}
		return list[i].Pos.Col < list[j].Pos.Col
	})
	var b strings.Builder
	seen := map[string]bool{}
	for _, x := range list {
		kind := "error"
		if x.Warning {
			kind = "warning"
		}
		line := fmt.Sprintf("%s: %s: %s", x.Pos, kind, x.Msg)
		if seen[line] {
			continue
		}
		seen[line] = true
		if color {
			c := "\x1b[31m"
			if x.Warning {
				c = "\x1b[33m"
			}
			line = fmt.Sprintf("%s: %s%s\x1b[0m: %s", x.Pos, c, kind, x.Msg)
		}
		b.WriteString(line + "\n")
	}
	return b.String()
}
