package compiler

// ResetState clears the package-level tables the checker and lowering fill
// while compiling (interned types, per-call marks, C layouts). bic compiles
// once per process and never needs it; a long-running tool such as the
// language server calls it before each analysis, so the tables do not grow
// without bound and nothing from an earlier analysis leaks into the next.
// It must not run while another compilation is in progress.
func ResetState() {
	tt = newTypeTable()
	rangeTypes = map[Type]*RangeT{}
	implTargetCache = map[*ImplDecl]Type{}
	argPos = map[*Call]bool{}
	opAssignMethods = map[Pos]*FuncInst{}
	awaitDirect = map[*Call]bool{}
	listLits = map[*ArrayLit]bool{}
	reduceInner = map[*Symbol]*Symbol{}
	loopStack = nil
	inDefer = 0
	parApproved = false
	cLayouts = map[*CNamedT][2]int64{}
	cFieldOffs = map[*Field]int64{}
	curPos = Pos{}
}
