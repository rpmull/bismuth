// tool_shaderbin: precompiled shader binaries (shaderbin.bi, a port of
// cmd/bic/shaderbin.go): the cache keys match Go's, so a cache written by
// one bic serves the other, and hosts without a shader compiler make none.

import tests.t;
import shaderbin;
import mshader.sir;
import minstall.osys;

fn register(ref t.Suite s) {
    ref s.add("TestShaderCacheKey");
    ref s.add("TestShaderBinaryModes");
}

fn run(str name, ref t.T tt) : bool {
    if name == "TestShaderCacheKey" { TestShaderCacheKey(ref tt); return true; }
    if name == "TestShaderBinaryModes" { TestShaderBinaryModes(ref tt); return true; }
    false
}

// The first 16 bytes of SHA-256("dxbc\0<compiler>\0<profile>\0<entry>\0<hlsl>")
// in hex, as Go's cachedBinary names the file.
fn TestShaderCacheKey(ref t.T tt) {
    let got = shaderbin.cacheKey("dxbc", "d3dcompiler_47 flags 34816", "vs_5_0\x00v_main\x00float4 v_main() \{\}");
    let want = "f4edd74f7d55bb23eb6e5e1281a7ef36";
    if got != want { ref tt.errorf("cacheKey = {got}, want {want}"); }
    for c in [[sir.VERTEX, 0], [sir.FRAGMENT, 1], [sir.COMPUTE, 2]] {
        let p = shaderbin.profile(c[0]);
        let want2 = if c[1] == 0 { "vs_5_0" } else if c[1] == 1 { "ps_5_0" } else { "cs_5_0" };
        if p != want2 { ref tt.errorf("profile({c[0]}) = {p}, want {want2}"); }
    }
}

// Only Windows makes DXBC and only macOS Metal libraries; a build for
// another target makes neither, bic shader (all) makes what the host can.
fn TestShaderBinaryModes(ref t.T tt) {
    if osys.getenv("BIC_SHADER_BINARIES") == "0" {
        ref tt.skip("BIC_SHADER_BINARIES=0");
        return;
    }
    let h = osys.hostOS();
    for target in ["linux", "windows", "darwin"] {
        var want = 0;
        if h == "windows" && target == "windows" { want = shaderbin.DXBC; }
        if h == "darwin" && target == "darwin" { want = shaderbin.METAL; }
        let got = shaderbin.modes(target, false);
        if got != want { ref tt.errorf("modes({target}) on {h} = {got}, want {want}"); }
    }
    var all = 0;
    if h == "windows" { all = shaderbin.DXBC; }
    if h == "darwin" { all = shaderbin.METAL; }
    let got = shaderbin.modes("linux", true);
    if got != all { ref tt.errorf("modes(all) on {h} = {got}, want {all}"); }
}
