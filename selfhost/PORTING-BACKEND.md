# Porting the IR, optimizer and backends: conventions

The Go compiler's IR (`compiler/ir`), optimizer (`compiler/opt`), backends
(`compiler/backend`, `compiler/x86`, `compiler/arm64`) and object writers
(`compiler/elf`, `compiler/pe`, `compiler/macho`, `compiler/dbg`) are ported
to Bismuth faithfully, one Go file to one Bismuth module, so that for the
same input the Bismuth port produces the same output as Go: the same
printed IR after each pass, the same machine code, the same executable
bytes. That is how the port is tested.

## Layout

| Go package | Bismuth directory | import |
|---|---|---|
| compiler/ir | `selfhost/mir/` | `import mir.ir;` (alias `ir`), `import mir.analysis;` ... |
| compiler/opt | `selfhost/mopt/` | `import mopt.sroa;` ... |
| compiler/backend | `selfhost/mbe/` | `import mbe.isel;` ... |
| compiler/x86 | `selfhost/mx86/` | |
| compiler/arm64 | `selfhost/marm64/` | |
| compiler/elf, pe, macho, dbg | `selfhost/melf/`, `mpe/`, `mmacho/`, `mdbg/` | |

Each Go file `F.go` becomes `F.bi` in its directory. A module's alias is
its file name, so call another file's function as `sroa.run(ref f)`. A
module must not define a function or local variable with the name of a
module it imports.

## The IR

`mir/ir.bi` holds the data model (read it first): a `Func` owns its values
and blocks as parallel lists indexed by id.

| Go | Bismuth |
|---|---|
| `ir.Type` | `int` (`ir.I64`, `ir.PTR`, ...) |
| `ir.Op`, `ir.Pred`, `ir.BlockKind` | `int` constants (`ir.OP_ADD`, `ir.PRED_SLT`, `ir.BLOCK_IF`) |
| `*ir.Value` | value id (`int`, `-1` for nil) |
| `v.Op, v.Type, v.Args, v.Block, v.AuxInt, v.AuxFloat, v.Aux2, v.Sym, v.Pos, v.Uses` | `f.vOp[v]`, `f.vType[v]`, `f.vArgs[v]`, `f.vBlock[v]`, `f.vAuxInt[v]`, `f.vAuxFloat[v]`, `f.vAux2[v]`, `f.vSym[v]`, `f.vPos[v]`, `f.vUses[v]` |
| `v.Sig` | `f.vSig[v]`, an index into `f.sigs` (-1 for nil); `f.sig` is the function's own |
| `v.ID` | the id itself |
| `*ir.Block` | block id; `b.Kind, Values, Controls, Succs, Preds, SwitchVals, Likely, Pos` are `f.bKind[b]` ... `f.bPos[b]` |
| `f.Blocks` | `f.blocks` (live blocks, entry first) |
| `v.Block == nil` | `f.vBlock[v] == -1` |
| `b.NewValue(op, t, args...)` | `ref f.append(b, op, t, args)` or `append0..append3` |
| `f.NewValue(op, t, args...)` | `ref f.newValue(op, t, args)` or `newValue0..newValue3` |
| methods of Value, Block, Func | methods of `Func` taking the value or block id first: `ref f.setArg(v, i, a)`, `ref f.removePred(b, i)`, `f.numPhis(b)` ... |
| `ir.Pos` | `int`, packed: `ir.mkPos`, `ir.posFile`, `ir.posLine`, `ir.posCol`, `ir.posInl` |
| `*ir.Module`, `*ir.Global` | `ir.Module` (funcs, globals: lists of structs), `ir.Global` |
| `m.Func(name)` | `m.funcIndex(name)` (-1 if none), then `ref m.funcs[i]` |
| a pass over `f *ir.Func` | `fn pass(ref ir.Func f)`; one needing the module takes `ref ir.Module m` and works on `ref m.funcs[i]` |
| `map[*ir.Value]T`, `map[*ir.Block]T` | a `List<T>` indexed by id, sized `f.numValues()` / `f.numBlocks()` (grow it when the pass creates values), or `util.IntMap` |
| `map[string]T` | `util.StrMap` (values must be >= 0) or parallel lists |
| float64 bits | `core.bitcast<int>(x)`, `core.bitcast<f64>(bits)`; `ir.roundF32` is `float64(float32(x))` |
| `uint64` arithmetic | `int` with explicit unsigned helpers where it matters (comparisons, division, right shifts) |

Several results: return a small struct, or the first result and set
fields of a state struct the caller reads at once. Closures become helper
functions. `defer` becomes explicit code at every return. `panic` stays
`panic(...)`. `sort.Slice` becomes a hand-written stable sort with the
same ordering (results must match Go's exactly).

Iterating a list while the loop body changes it: copy the list first
(`let vs = f.bValues[b];` copies) when Go's `range` would have read the old
slice.

## Language

Write the plain style the rest of `selfhost/` uses: structs, `List`,
`StrBuf`, `util.StrMap`/`util.IntMap`, `while` and `for x in list` loops,
`match`, string interpolation (a literal `{` in a string is written `\{`).
No closures, no generic functions or types of your own, no nullable types.
Build with the Go compiler to check a module compiles:

```bash
cd selfhost && /tmp/claude-0/bic build --no-lint -o /tmp/x some_test_driver.bi
```

## Testing against Go

`bic ir FILE.bi` prints a program's IR after optimization; `-O0` turns the
optimizer off (see `cmd/bic/main.go` for the flags). `mir/parse.bi` and
`mir/print.bi` read and print that text, so a ported pass can be run on
Go's unoptimized IR and its printed result compared with Go's. Small Go
programs in a scratch directory (not committed) can drive the Go packages
directly for finer comparisons.
