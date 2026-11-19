# Bismuth for VS Code

Syntax highlighting for `.bi` files and a client for **bils**, the Bismuth
language server.

## Install

1. Install the toolchain, which puts `bils` (and `bic`) on your PATH; see
   [Installing](../../docs/tooling.md#installing):

   ```sh
   curl -fsSL https://git.philab.io/ryan/bismuth/raw/main/scripts/install.sh | sh
   ```

2. Build and install the extension:

   ```sh
   cd editors/vscode
   npm install
   npx @vscode/vsce package
   code --install-extension bismuth-0.1.0.vsix
   ```

## Settings

| Setting | Default | |
|---|---|---|
| `bismuth.server.path` | `bils` | the server binary; `bic` works too with `bismuth.server.args: ["lsp"]` |
| `bismuth.server.args` | `[]` | extra arguments |
| `bismuth.lint` | `true` | naming-convention warnings |
| `bismuth.trace.server` | `off` | log LSP traffic to the output channel |

**Bismuth: Restart Language Server** restarts bils after you rebuild it.
