// bils: the Bismuth language server as a program of its own (Go's
// cmd/bils): `bils` is `bic lsp`, with the standard library embedded.

import mlsp.server;
import std.os;

fn main() {
    let args = os.args();
    var rest = List<str>();
    var i = 1;
    while i < args.len() {
        ref rest.push(args[i]);
        i += 1;
    }
    let rc = server.lspMain(rest, "");
    core.flushStdout();
    os.exit(rc);
}
