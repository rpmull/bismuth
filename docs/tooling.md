# Bismuth tooling

The toolchain is two binaries built from this repository:

| Binary | What |
|---|---|
| `bic` | compiler (`build`, `run`, `check`, `ir`), C binding generator (`bindgen`), formatter (`fmt`) and language server (`lsp`) |
| `bils` | the language server on its own, for editors that expect a dedicated binary |

```sh
scripts/install.sh          # go build both into ~/.local/bin
# or
go install ./cmd/bic ./cmd/bils
```

## bic bindgen

```sh
bic bindgen gfx.h -o gfx.bi           # bindings for Linux, Windows and macOS
bic bindgen --lib raylib -I include raylib.h -o raylib.bi
bic bindgen --target windows gfx.h    # one target, to stdout
```

Writes a C header's functions, structs, enums and macros as Bismuth
declarations (`extern c fn`, `struct`, `type`, `const`) to check in, so
building needs no C compiler (generating does: it runs `$CC`, else `cc`).
Functions are linked from the library `--lib` names, by default the
header's name (`gfx` links `libgfx.so`, `gfx.dll` or `libgfx.dylib`).
When the declarations differ between targets, each gets its own file
(`gfx_linux.bi`, `gfx_windows.bi`, `gfx_darwin.bi`) and `import gfx`
picks the target's. What it cannot translate is left out with a note on
stderr. See [c-interop.md](c-interop.md).

## bic fmt

```sh
bic fmt file.bi             # print the formatted file
bic fmt -w src/             # rewrite every .bi file under src/
bic fmt --check .           # list unformatted files, exit 1 if any (for CI)
bic fmt < in.bi > out.bi    # stdin to stdout
```

The formatter normalizes layout and never changes a token:

- Lines are indented by bracket nesting, one level per line that opens
  brackets (`foo(a, {` indents its body once, not twice). A line that starts
  with closing brackets lines up with the line that opened them.
- A line that continues an expression gets one more level: it starts with
  `.`, `?.` or a binary operator, or the line before ended with one, or with
  `=`, `->`, `=>` or `:`.
- Trailing whitespace is removed, runs of blank lines collapse to one, and
  the file ends with one newline. CRLF files stay CRLF.
- Spacing inside a line is kept as written, so aligned struct fields and
  match arms stay aligned. The inside of multi-line strings and block
  comments is copied unchanged.

`--tabs` indents with tabs, `--indent n` sets the width (default 4). It
refuses files with unbalanced brackets or unterminated strings or comments,
naming the line.

## bils, the language server

`bils` speaks LSP 3.17 over stdio (`bic lsp` is the same server). It runs the
compiler's own lexer, parser and checker on the editor's unsaved text, so
editor diagnostics are exactly what `bic check` reports.

| Feature | Notes |
|---|---|
| Diagnostics | errors and naming-lint warnings as you type (250 ms after the last edit). Errors in an imported module are also shown on the `import` line of the file that imports it. |
| Hover | the declaration as source (`fn takeHit(ref self, int dmg)`, whole short structs and enums), its `//` doc comment, the inferred type of `let`/`var` bindings and narrowed types (`Player?` → `Player` inside `if me != null`). |
| Go to definition | locals, parameters, fields, methods, variants, types, constants, functions in other modules, and the standard library: std sources are written to the user cache directory (`~/.cache/bismuth/std-<hash>/`) so they open as files. |
| Go to type definition | the struct or enum of a value's type. |
| References, highlights | every use of the declaration in the analyzed program. |
| Rename | locals, parameters, fields, functions, methods, types, variants and constants declared in the workspace; std and C symbols are refused. |
| Completion | after `.`/`?.`: fields, methods (only those whose `impl` applies to the receiver), variants and static functions of a type, public members of a module or C header; elsewhere: locals in scope, module declarations, the prelude, primitive types, std modules, keywords and snippets; after `import`: std modules and sibling `.bi` files. |
| Signature help | parameters of the function being called, with the active one; `self` is left out for method calls. |
| Formatting | `bic fmt` with the editor's tab size and tabs/spaces setting. |
| Inlay hints | the inferred type before each `let`/`var` name written without one. |
| Semantic tokens | types, structs, enums, functions, methods, parameters, variables, fields, variants, modules; modifiers `declaration`, `readonly` (`let`, constants) and `defaultLibrary` (std). |
| Symbols | document outline (structs with fields, enums with variants, impls with methods, functions, constants, types) and workspace symbol search over every `.bi` file under the workspace folders. |

Positions use UTF-8 when the client offers it and UTF-16 otherwise.

Settings (`initializationOptions` or the `bismuth` section of
`workspace/didChangeConfiguration`):

```json
{ "lint": true }
```

`lint: false` silences the naming-convention warnings, like `bic --no-lint`.

Flags: `bils --log FILE` (or `--log -` for stderr) logs each analysis and
its time; `--delay 500ms` changes the diagnostics delay.

### How it works

`compiler.Analyze` parses and checks a file and everything it imports, using
open editor buffers in place of files on disk, then builds an index from
source positions to declarations. The checker already records what each
name resolves to on the AST (`Ident.Sym`, `Member.Field`, `Call.Inst`, ...),
and checks each generic function once per instantiation on a clone that
keeps the original positions, so the index walks every checked body and
keys each resolved name by its position. Generic functions that are never
instantiated are not type-checked; their globals still resolve, their
locals do not.

Completion after a dot patches the text with a placeholder name when
nothing has been typed after the dot yet, analyzes it even if the edit left
the file with syntax errors, and lists the members of the receiver's type.
The compiler keeps some package-level tables; `compiler.ResetState` clears
them before each analysis so a long-running server neither grows nor mixes
up analyses, and the server runs one analysis at a time.

### Limits

- References and rename cover the analyzed program: the file and the modules
  it imports. A module imported by several programs is renamed in the
  program you rename from.
- Named arguments (`spawn(origin, count: 40)`) are not renamed with their
  parameter.
- Hover and navigation inside std files opened from a definition are not
  supported; they show no diagnostics.

## Editors

See [`editors/`](../editors): a VS Code extension with a TextMate grammar,
Neovim and Helix configurations. Sulfur ships Bismuth as an optional
language extension.
