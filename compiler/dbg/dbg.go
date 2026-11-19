// Package dbg writes debug information for bic's executables: DWARF 4
// (.debug_info, .debug_abbrev, .debug_line, .debug_loc, .debug_aranges)
// for ELF and Mach-O, and CodeView in a PDB file for PE.
//
// The backend describes the program with an Info: the source files, and for
// each function its code range, its line table (code offset, file, line)
// and its variables with where they live over which code ranges. Code
// offsets are relative to the start of the program's code; the writers take
// the address the code is loaded at.
package dbg

import "git.philab.io/ryan/bismuth/compiler/ir"

// Arch is the target instruction set, which fixes register numbers.
type Arch uint8

const (
	AMD64 Arch = iota
	ARM64
)

// Info describes a program for the debugger.
type Info struct {
	Arch     Arch
	Producer string
	// Name is the main source file and CompDir the directory the build ran
	// in, which relative file names are resolved against.
	Name, CompDir string
	// Files are the source file names; Line.File and Func.File index it
	// from 1 (0 is no file).
	Files []string
	Funcs []Func
	// CodeSize is the size of the program's code.
	CodeSize uint64
}

// Func is one function's code and debug information.
type Func struct {
	Name     string
	File     int
	Line     int
	Lo, Hi   uint64 // code range [Lo, Hi)
	External bool
	// Artificial marks code the compiler generated (glue, thunks).
	Artificial bool
	// Lines are the rows of the line table in increasing address order:
	// from Addr on, the code is File:Line. Line 0 is code without a source
	// line.
	Lines []Line
	Vars  []Var
	// FrameSize is the distance from the stack pointer after the prologue
	// to the canonical frame address (the stack pointer before the call),
	// used by CodeView's frame description; 0 if unknown.
	FrameSize uint32
}

// Line is a row of the line table.
type Line struct {
	Addr uint64
	File int
	Line int
	Col  int
}

// Var is a variable or parameter.
type Var struct {
	Name  string
	Type  *ir.DbgType
	File  int
	Line  int
	Param int // 1-based parameter number, 0 for a local
	// Locs are where the variable lives: a single entry with Lo == Hi == 0
	// covers the whole function; otherwise each entry covers [Lo, Hi).
	// No entries: optimized out.
	Locs []Loc
}

// LocKind is how a location finds the variable.
type LocKind uint8

const (
	LocReg   LocKind = iota // in register Reg
	LocMem                  // in memory at Reg + Off
	LocDeref                // in memory at the address stored at Reg + Off
	LocConst                // the constant Const (an integer, or a float's bits) of Size bytes
)

// Loc is a variable's location over the code range [Lo, Hi).
type Loc struct {
	Lo, Hi uint64
	Kind   LocKind
	// Reg is a machine register in the backend's numbering: on x86-64,
	// 0-15 are RAX..R15 in encoding order and 16-31 XMM0-15; on arm64,
	// 0-30 are X0-X30, 31 is SP and 32-63 are V0-V31.
	Reg   int
	Off   int64
	Const int64
	Size  int64 // LocConst: the value's size in bytes
}

// SP is the stack pointer in the backend's numbering.
func (a Arch) SP() int {
	if a == ARM64 {
		return 31
	}
	return 4
}

// Whole reports whether the location list is one location for the whole
// function.
func wholeFunc(locs []Loc) bool { return len(locs) == 1 && locs[0].Lo == 0 && locs[0].Hi == 0 }
