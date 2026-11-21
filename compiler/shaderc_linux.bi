// shaderc on Linux: no shader binary compilers (cmd/bic/shaderbin_other.go);
// programs compile their shaders' source when they load them.

const NOCOMP = "no compiler on this host";

fn compilerID(view str kind) : str { "{kind}" }

fn compileDXBC(view str hlsl, view str name, view str entry, view str prof, ref str err) : str {
    err = NOCOMP;
    ""
}

fn compileMetalLib(view str msl, view str name, ref str err) : str {
    err = NOCOMP;
    ""
}
