# Porting the checker: conventions

The checker is ported from `compiler/*.go` to Bismuth file by file. Every
port must follow these conventions so the files fit together. Read
`checker.bi` (the core: state, symbols, scopes, type resolution,
instantiation, layout, the queue) and `types.bi` (the type table) first.

## Where things go

| Go file | Bismuth module |
|---|---|
| check.go, `needsDrop` (lower.go) | `checker.bi` (methods on `Checker`) |
| types.go | `types.bi` (the table) and `checker.bi` (sizeOf, subst, unify) |
| check_expr.go | `cexpr.bi` |
| check_call.go | `ccall.bi` |
| check_stmt.go | `cstmt.bi` |
| narrow.go | `cnarrow.bi` |
| const.go | `cconst.bi` |
| check_virtual.go | `cvirt.bi` |
| check_serde.go | `cserde.bi` |
| tasksafety.go | `ctask.bi` |
| cimport.go | `cimport.bi` |

A Go method `func (c *Checker) name(args) results` in file F becomes a free
function `fn name(ref checker.Checker c, args) : result` in F's module,
with the same name. Callers in other modules write `cexpr.check(ref c, e,
want)`; inside the module, `check(ref c, e, want)`. Methods of `checker.bi`
are called `ref c.resolveType(te)` (or `c.typeStr(t)` for `view` ones).
Modules import each other freely (cyclic imports are fine). A module must
not declare a function with the same name as a module it imports (a
function `check` and the module alias `check` clash, which is why the core
is `checker`).

## Values

| Go | Bismuth |
|---|---|
| `Type` | `int`, an id in `c.ty` (types.Types); `nil` is `-1`; prims are their kind (`types.K_I64`, ...); `tVoid` is `types.K_VOID`, `tUInt` is `types.K_UINT` |
| `*StructT`, `*EnumT`, ... | the type id; per-struct data is `c.ty.s*[c.ty.info[t]]`, per-enum `c.ty.e*[...]` |
| `*Field`, `*Variant`, `*VSlot`, `*VImpl` | ids into `c.ty.f*`, `c.ty.v*`, `c.ty.sl*`, `c.ty.vi*` |
| `Expr`, `Stmt`, `Pattern`, `TypeExpr`, decls | node ids into `c.tr` (ast.Ast); `nil` is `-1` |
| `*Symbol` | id into `c.sy*` |
| `*Scope` | id into `c.sc*`: `c.lookupIn(sc, name)`, `c.scopeGet`, `ref c.scopePut`, `ref c.newScope(parent)`; `Paths` is `c.scPaths[sc]` (a StrMap path -> type) |
| `*FnCtx` | id into `c.cx*` (`Kind` is `CX_FN`, `CX_LAMBDA`, `CX_PAR`) |
| `*FuncInst` | id into `c.fi*`; `PTypes` is a list of mode, type pairs |
| `*Module` | id into `c.m*` |
| `map[string]Type` env | an env id: `c.envGet`, `ref c.envSet`, `ref c.newEnv()`, `ref c.copyEnv(e)`; `nil` is `-1` |
| `*ConstVal` | id into `c.cv*` (`CV_INT`, ...); `nil` is `-1` |
| `Pos` | a node id (its position); `p.String()` is `c.posStr(node)` |
| `ParamMode` | `ast.M_VALUE` (PCopy), `ast.M_REF`, `ast.M_VIEW`; `m.String()` is `types.modePrefix(m)` |
| `[]T` | `List<int>` (or `List<str>`) |
| `map[*X]bool` | `List<bool>` indexed by id, or `util.IntMap` |
| operator strings | token kinds (N_BINARY.a ...); `checker.opStr(k)` gives Go's spelling |

Several results: return the first, and set `c.out1`, `c.out2`, `c.outOk`
or `c.outStr` just before returning; the caller reads them right after the
call. Closures become explicit code or small helper functions. `defer`ed
restores become explicit restores before every return.

Errors: `c.errf(p, "x %s", t)` is `ref c.errf(node, "x {c.typeStr(t)}")`;
`%d` is plain interpolation; `%q` is `checker.quote(s)`; warnings are
`ref c.warnf(node, msg)` (skipped in std modules) or `ref c.diag(node, msg,
true)` when Go calls `c.d.Warnf` directly. Messages must match Go's
exactly: tests compare them.

## The tree

`ast.bi` documents each node kind's slots; the parser (`parser.bi`) is a
port of `parser.go`, so each Go node has one counterpart:

| Go | Bismuth node |
|---|---|
| Ident{Name} | N_NAME s |
| SelfExpr | N_SELF |
| IntLit{Val, Suffix} | N_INT a value (int64), s suffix |
| FloatLit{Text, Suffix} | N_FLOAT s text |
| StrLit (no interpolation) | N_STR s (f 1 raw) |
| StrLit with parts | N_INTERP list of parts: N_STR literal text, or an expression, or N_FMT (a expression, s spec) |
| CharLit / BoolLit / NullLit | N_CHAR a / N_BOOL a / N_NULL |
| Member{X, Name, Safe} | N_FIELD a X, s name, f 1 for `?.` |
| Index{X, Idx} | N_INDEX a X, list all indices (b is the first one, the same node) |
| Call{Fn, TypeArgs, Args, RefMarked} | N_CALL a callee, list args, list2 type args, f 1 ref-marked; an Arg with a Name is N_NAMEDARG (s name, a X); a `ref x` argument is N_REF a x |
| TypeTest{X, Type, As} | N_TYPETEST a, b type, c 1 for `as` |
| Unary{Op, X} | N_UNARY a op token, b X |
| Binary{Op, L, R} | N_BINARY a op token (parser.OP_SHR for `>>`), b L, c R |
| Try / Unwrap / Ternary | N_TRY a / N_UNWRAP a / N_TERNARY a, b, c |
| RangeExpr | N_RANGE a lo, b hi, c inclusive |
| Lambda{Params, Body} | N_LAMBDA list N_PARAM, a body |
| StructLit{Type, Fields, New} | N_STRUCTLIT a type (-1 anonymous), list N_FIELDINIT (s name, a X), f 1 for `new` |
| EnumShort{Name} | N_ENUMSHORT s |
| TupleLit / ArrayLit | N_TUPLE list / N_LISTLIT list |
| Block{Stmts, Tail} | N_BLOCK list statements, a tail (-1) |
| IfExpr{Cond, Then, Else} | N_IF a, b, c |
| MatchExpr{X, Arms} | N_MATCH a, list N_ARM (list patterns, e guard, a body) |
| UnsafeExpr / Await / Spawn / RefExpr | N_UNSAFE a / N_AWAIT a / N_SPAWN a / N_REF a |
| SizeofExpr / OffsetofExpr | N_SIZEOF a type / N_OFFSETOF a type, s field (N_ALIGNOF a type) |
| a type used as a value (`List<int>.new`) | N_TYPEEXPR a type |
| PWild / PNull | N_PWILD / N_PNULL |
| PLit | N_PINT (a value; f 1 a char; b 1 a bool), N_PSTR s, N_PLIT a (a float literal) |
| PRange | N_PRANGE a lo value, b hi value, c inclusive, f 1 chars |
| PVariant{Qual, Name, Binds, HasParens} | N_PNAME s (possibly `Qual.Name`), list N_NAME binds, f 1 with parentheses |
| LetStmt{Var, Type, Name, Names, X} | N_LET c 1 for var, a type, s name, b X; f 1 destructures into list (N_NAME) |
| AssignStmt{Op, L, R} | N_ASSIGN a op token, b L, c R |
| ExprStmt / ReturnStmt / DeferStmt | N_EXPRSTMT a / N_RETURN a / N_DEFER a |
| WhileStmt | N_WHILE a cond, b body |
| ForStmt over a range | N_FORRANGE a lo, b hi, c body, d inclusive, s first name, s2 index name, f FOR_*, list more iterators (N_FORITER s, a), list2 reduce clauses (N_REDUCE a op token, s name, s2 op text, b init) and options (N_FIELDINIT) |
| ForStmt over a value | N_FORIN a X, b body, otherwise as N_FORRANGE |
| AssertStmt | N_ASSERT a, b message, f 1 comptime |
| FnDecl | N_FN s, list N_PARAM (s, a type, b mode, c default), a result, b body (-1), c receiver mode (M_NONE without self), e type params (holder whose list is N_TYPEPARAM s, list bound names), f FN_*, list2 attributes |
| StructDecl | N_STRUCT s, list members (N_FIELDDECL, and N_FN methods with FN_INSTRUCT), a base, e type params, s2 endianness, f ST_PACKED |
| EnumDecl / VariantDecl | N_ENUM s, list N_VARIANT (s, list N_PARAM fields, a from-type), e type params |
| ImplDecl | N_IMPL a target, e type params, list N_FN; a struct's own methods use the N_STRUCT node as their impl (`c.fnImpl.get(fd)`) |
| FnDecl.Mod, StructDecl.Mod, ... | `c.modOf(decl)` |
| FnDecl.Impl | `c.fnImpl.get(fd)` (-1 for none) |
| FnDecl.HasSelf / SelfMode | `c.hasSelf(fd)` / `c.tr.c[fd]` |
| decl.TypeParams | `c.typeParamNames(decl)`, `c.typeParamNodes(decl)`, `c.typeParamCount(decl)` |
| TyName{Mod, Name, Args} | N_TNAME s (`Mod.Name`) or N_TLIST (List<a>): `c.tnMod`, `c.tnName`, `c.tnArgs` |

`unparen(e)` in Go also has to skip N_PAREN, which the Bismuth parser keeps.

## Annotations

What the checker records on nodes lives in per-node lists on `Checker`
(grown by `ref c.grow()` whenever nodes are added; `cloneExpr` does it):

| Go field | list |
|---|---|
| `e.T` / `e.To` (setTy, setConv) | `c.nT` / `c.nTo` (`ref c.setTy(e, t)`, `c.tyOf(e)`) |
| Ident.Sym, SelfExpr.Sym, Member.Sym, LetStmt.Sym, Param.Sym (N_PARAM), ForStmt's first iterator Sym (on the for node), ForIter.Sym (N_FORITER), ReduceSpec.Sym (N_REDUCE), IfExpr.Narrow | `c.nSym` |
| IfExpr.NarrowElse, ForStmt.IndexSym, PVariant.BindAll | `c.nSym2` |
| Ident.Inst, Member.Method, Call.Inst, Unary.Method, Binary.Method, StructLit.NewFn, Index.Slot, ArrayLit.ListNew, ForStmt.Len | `c.nInst` |
| Member.Deref, ArrayLit.ListPush, ForStmt.Slot | `c.nInst2` |
| Member.Kind (MK_*), Call.Kind (CK_*), Binary.Special (0 "", 1 "op", 2 "eq", 3 "cmp"), ForStmt.How (0 "", 1 "range", 2 "index", 3 "iter", 4 "array") | `c.nKind` |
| Member.Field, Member.Variant, Call.Variant, EnumShort.Variant, PVariant.Variant, Try.Wrap, ReturnStmt.Wrap, TypeTest.Target, StructLit.ST, Call.ConvTo, ForStmt.Elem, Lambda.Ret, SizeofExpr.Val, OffsetofExpr.Val | `c.nRef` |
| Member.Index, Member.VRecv, Call.VRecv, ForStmt.Elem2, Lambda.ID, Spawn.ID, ForStmt.ID | `c.nRef2` |
| Member.VSlot, Call.VSlot, Member.CSym, Call.CSym, Call.Callee, Lambda.Ctx, ForStmt.Ctx | `c.nRef3` |
| Call.Recv / Call.RecvMode | `c.nRecv` / `c.nMode` |
| Member.Builtin, Call.Builtin, Index.Builtin | `c.nStr` |
| Call.Final, StructLit.Final, LetStmt.Syms, PVariant.Syms | `c.nL1` (`ref c.setL1(n, list)`, `c.l1(n)`) |
| Call.Modes | `c.nL2` |
| Call.RecvVia; ForStmt [Next, IterFn] | `c.nL3` |
| Call.Variadic | `c.nL4` |
| Member.Safe and Call.Safe set by the checker, ThroughRc, RecvDeref, LazyTask, Super, TypeTest.Handle / Null, Binary.Swap, Try.Nullable, Block.Diverges, Await.OnTask, ReturnStmt.AsErr | `c.nFlags` bits NF_* (`c.hasFlag`, `ref c.setFlag`) |

Checker lists that Go keeps (Spawns, Lambdas, ParFors, Tests, Hot) are
`c.spawns`, `c.lambdas`, ... (node or instance ids).

## Language

Write the plain style the rest of `selfhost/` uses: structs, `List`,
`StrBuf`, `util.StrMap`/`util.IntMap`, `while` and `for x in list` loops,
`match` on integers and strings, string interpolation (a literal `{` in a
string is written `\{`). No closures, no generic functions or types of
your own, no nullable types. Build with the Go compiler to check:

```bash
cd selfhost && /tmp/claude-0/bic build --no-lint -o /tmp/chk checktest.bi
```
