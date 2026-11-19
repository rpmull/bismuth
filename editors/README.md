# Editor support

| Editor | What | Where |
|---|---|---|
| VS Code (and Open VSX hosts such as Sulfur, VSCodium) | TextMate grammar, language configuration, bils client | [`vscode/`](vscode) |
| Neovim 0.10+ | filetype, indentation, bils via `vim.lsp.start` | [`nvim/bismuth.lua`](nvim/bismuth.lua) |
| Helix | language entry and bils | [`helix/languages.toml`](helix/languages.toml) |
| Sulfur | built-in optional language extension (`bismuth`) | Extensions → Optional language extensions |
| Anything else with LSP | run `bils` (or `bic lsp`) on stdio for files ending in `.bi` | |

The grammar in `vscode/syntaxes/bismuth.tmLanguage.json` is plain TextMate
JSON (scope `source.bismuth`) and works in any highlighter that reads
TextMate grammars (Sublime Text, Shiki, GitHub Linguist, Zed).

See [`docs/tooling.md`](../docs/tooling.md) for what the language server
does.
