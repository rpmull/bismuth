// dbg: debug information for bic's executables (a port of
// compiler/dbg/dbg.go): the backend describes the program with an Info
// (source files, and for each function its code range, line table and
// variables with their locations), which dwarf.bi writes as DWARF 4.
// Code offsets are relative to the start of the program's code.
//
// Debugger types (Go's *ir.DbgType) are ids into the Info's Types table;
// -1 is nil.

const AMD64 = 0;
const ARM64 = 1;

// type kinds (Go's ir.DbgKind)
const DBG_SIGNED = 0;
const DBG_UNSIGNED = 1;
const DBG_BOOL = 2;
const DBG_FLOAT = 3;
const DBG_CHAR = 4;
const DBG_POINTER = 5;
const DBG_STRUCT = 6;
const DBG_ARRAY = 7;

// Types is a table of debugger types: kind, name, size, element (-1 for
// none), array length and struct fields.
struct Types {
    List<int> kind;
    List<str> name;
    List<int> size;
    List<int> elem;
    List<int> len;
    List<List<str>> fName;
    List<List<int>> fOff;
    List<List<int>> fType;
}

fn newTypes() : Types {
    Types {
        kind: List<int>(), name: List<str>(), size: List<int>(), elem: List<int>(), len: List<int>(),
        fName: List<List<str>>(), fOff: List<List<int>>(), fType: List<List<int>>(),
    }
}

impl Types {
    fn add(ref self, int kind, str name, int size, int elem, int len) : int {
        ref self.kind.push(kind);
        ref self.name.push(name);
        ref self.size.push(size);
        ref self.elem.push(elem);
        ref self.len.push(len);
        ref self.fName.push(List<str>());
        ref self.fOff.push(List<int>());
        ref self.fType.push(List<int>());
        self.kind.len() - 1
    }
}

// location kinds
const LOC_REG = 0;
const LOC_MEM = 1;
const LOC_DEREF = 2;
const LOC_CONST = 3;

// Loc is a variable's location over the code range [lo, hi).
struct Loc {
    int lo;
    int hi;
    int kind;
    int reg;
    int off;
    int konst;
    int size;
}

// Var is a variable or parameter. Locs with one entry with lo == hi == 0
// cover the whole function; none: optimized out.
struct Var {
    str name;
    int typ;
    int file;
    int line;
    int param;
    List<Loc> locs;
}

// Func is one function's code and debug information. The line table rows
// (lAddr, lFile, lLine, lCol) are in increasing address order.
struct Func {
    str name;
    int file;
    int line;
    int lo;
    int hi;
    bool external;
    bool artificial;
    List<int> lAddr;
    List<int> lFile;
    List<int> lLine;
    List<int> lCol;
    List<Var> vars;
    int frameSize;
}

// Info describes a program for the debugger.
struct Info {
    int arch;
    str producer;
    str name;
    str compDir;
    List<str> files;
    List<Func> funcs;
    int codeSize;
    Types types;
}

fn newInfo() : Info {
    Info { arch: AMD64, producer: "", name: "", compDir: "", files: List<str>(), funcs: List<Func>(), codeSize: 0, types: newTypes() }
}

// sp is the stack pointer in the backend's numbering.
fn sp(int arch) : int { if arch == ARM64 { 31 } else { 4 } }

// wholeFunc reports whether the location list is one location for the
// whole function.
fn wholeFunc(view List<Loc> locs) : bool { locs.len() == 1 && locs[0].lo == 0 && locs[0].hi == 0 }
