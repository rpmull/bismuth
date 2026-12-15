// tooltests: registers and dispatches this area's unit tests (see tests/t.bi):
// the tools' Go tests (cmd/bic, lsp, format, install, std), one module per
// Go test file.

import tests.t;
import tests.tool_app;
import tests.tool_bimake;
import tests.tool_dlls;
import tests.tool_embed;
import tests.tool_fixarrows;
import tests.tool_format;
import tests.tool_install;
import tests.tool_lsp_server;
import tests.tool_lsp_target;
import tests.tool_profile;
import tests.tool_shaderbin;
import tests.tool_transpile;
import tests.tool_transpile_go;
import tests.tool_transpile_c;
import tests.tool_transpile_rust;
import tests.tool_ts;

fn register(ref t.Suite s) {
    tool_app.register(ref s);
    tool_bimake.register(ref s);
    tool_dlls.register(ref s);
    tool_embed.register(ref s);
    tool_fixarrows.register(ref s);
    tool_format.register(ref s);
    tool_install.register(ref s);
    tool_lsp_server.register(ref s);
    tool_lsp_target.register(ref s);
    tool_profile.register(ref s);
    tool_shaderbin.register(ref s);
    tool_transpile.register(ref s);
    tool_transpile_go.register(ref s);
    tool_transpile_c.register(ref s);
    tool_transpile_rust.register(ref s);
    tool_ts.register(ref s);
}

// run runs test name if it is this area's, and reports whether it was.
fn run(str name, ref t.T tt) : bool {
    if tool_app.run(name, ref tt) { return true; }
    if tool_bimake.run(name, ref tt) { return true; }
    if tool_dlls.run(name, ref tt) { return true; }
    if tool_embed.run(name, ref tt) { return true; }
    if tool_fixarrows.run(name, ref tt) { return true; }
    if tool_format.run(name, ref tt) { return true; }
    if tool_install.run(name, ref tt) { return true; }
    if tool_lsp_server.run(name, ref tt) { return true; }
    if tool_lsp_target.run(name, ref tt) { return true; }
    if tool_profile.run(name, ref tt) { return true; }
    if tool_shaderbin.run(name, ref tt) { return true; }
    if tool_transpile.run(name, ref tt) { return true; }
    if tool_transpile_go.run(name, ref tt) { return true; }
    if tool_transpile_c.run(name, ref tt) { return true; }
    if tool_transpile_rust.run(name, ref tt) { return true; }
    if tool_ts.run(name, ref tt) { return true; }
    false
}
