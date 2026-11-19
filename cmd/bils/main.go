// Command bils is the Bismuth language server. Editors start it and talk
// the Language Server Protocol over stdin and stdout:
//
//	bils                 serve on stdio
//	bils --log -         also log to stderr
//	bils --version
//
// `bic lsp` runs the same server.
package main

import (
	"os"

	"git.philab.io/ryan/bismuth/lsp"
)

func main() {
	os.Exit(lsp.Main(os.Args[1:]))
}
