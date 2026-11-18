package main

import (
	"fmt"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// writeExe is replaced once the native backend lands.
func writeExe(m *ir.Module, path string, olevel int) error {
	return fmt.Errorf("native backend not available yet; use --interp")
}

// optimize is wired to package opt once it is complete.
func optimize(m *ir.Module, level int) error { return nil }
