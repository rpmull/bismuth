# Porting the rest of bic to Bismuth

The goal: the self-hosted compiler replaces the Go one. It must compile
everything the Go `bic` compiles (the whole language, the real `std`, every
program in `tests/run`, `samples`, `examples`, `bench`), report the errors
`tests/errors` expects, cover the targets and tools (`fmt`, `lsp`,
`bindgen`, `install`, Windows, macOS, arm64), and level or beat the Go
compiler's speed and its programs' speed. Then it is merged to main and
released.

## Status

| Part | State |
|---|---|
| Lexer, parser (whole grammar, a port of parser.go) | done: all 394 .bi files in the repository parse (old_arrow.bi fails as intended) |
| Checker (types.go, check*.go, narrow.go, const.go) | not started |
| Lowering with real layouts (lower*.go) | not started; gen.bi lowers the self-hosting subset with boxed values |
| Backend: floats, sized memory, memcpy, C ABI, dynamic ELF | not started |
| std compiled from source | not started (rt.bi is a stand-in runtime) |
| tests/run, samples, bench, errors | 8 subset test programs (selfhost/testdata) |
| Windows, macOS, arm64, tooling | not started |

## Design decisions

- AST: flat lists in ast.bi (kind, a..f, s, s2, two child lists); the field
  map is documented there. Errors in the parser are recorded, not fatal,
  so speculative parses back out.
- The new pipeline keeps aggregates in memory with the Go compiler's layouts
  (str is {ptr, len, buf}, structs inline, payload enums tagged unions,
  nullables value + flag byte) so the real std, packed structs and C interop
  work unchanged; it lowers to ir.bi, extended with float registers and
  sized memory operations.
- gen.bi (the subset lowering) stays until the new pipeline compiles the
  compiler itself with the bootstrap fixed point intact.
