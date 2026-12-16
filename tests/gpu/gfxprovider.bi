// gfx.provideVulkan, the hook a Vulkan driver linked into the program
// plugs into (OSMX has no Vulkan loader: a Venus client gives its
// vk_icdGetInstanceProcAddr there), and gfx.openPixels, the memory surface
// OSMX's windows are drawn through. The driver here is a fake: a C
// function that counts the lookups gfx makes and answers none of them,
// then passes them on to the system's loader where there is one, so a
// device opens through the hook alone and draws. Each check prints
// "ok <what>" or "FAIL <what>"; "skip: <why>" where no Vulkan opens.
import std.gfx;
import std.interop.dl;

const W = 16;
const H = 8;

// the fake driver's state: the vkGetInstanceProcAddr it passes lookups on
// to (0: it answers none) and how many it was asked
fn cells() : *int unsafe { mem.cast<int>(core.static<[2]int>("gfxprovider.cells")) }

export c fn fakeGetInstanceProcAddr(*u8 instance, *u8 name) : *u8 {
    unsafe {
        let c = cells();
        c[1] = c[1] + 1;
        if c[0] == 0 { return mem.null<u8>(); }
        core.bitcast<gfx.VkGetInstanceProcAddr>(core.bitcast<*u8>(c[0]))(instance, name)
    }
}

fn check(bool ok, str what) { print(ok ? "ok {what}" : "FAIL {what}"); }

// loader is the system's Vulkan loader, where there is one
fn loader() : dl.Lib? {
    for name in ["libvulkan.so.1", "vulkan-1.dll", "libvulkan.1.dylib"] {
        let l = dl.open(name);
        if l != null { return l; }
    }
    null
}

// triangle draws one colored triangle into the pass begun, with pip
fn triangle(gfx.Device dev, gfx.Pipeline pip, gfx.Bindings bind) {
    var enc = dev.encoder();
    ref enc.setPipeline(pip);
    ref enc.setBindings(bind);
    ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
    ref enc.draw(0, 3);
    dev.endPass();
}

fn main() {
    unsafe {
        let fake = core.bitcast<gfx.VkGetInstanceProcAddr>(core.fnAddr(fakeGetInstanceProcAddr));

        // a driver that answers nothing: open fails through it, and says why
        cells()[0] = 0;
        cells()[1] = 0;
        gfx.provideVulkan(fake);
        check(gfx.vulkanProvided(), "provideVulkan names a driver");
        match gfx.headless({ backend: .Vulkan }) {
            Ok(d) => {
                d.close();
                check(false, "a driver that answers nothing opens no device");
            },
            Err(e) => check("{e}".contains("vkCreateInstance") && cells()[1] > 0, "a driver that answers nothing: {e}"),
        }
        gfx.withdrawVulkan();
        check(!gfx.vulkanProvided(), "withdrawVulkan forgets it");

        let lm = loader();
        if lm == null {
            // OSMX: no loader, so with no driver linked in there is no Vulkan
            match gfx.headless({ backend: .Vulkan }) {
                Ok(d) => {
                    d.close();
                    print("skip: Vulkan opened with no loader to pass lookups on to");
                },
                Err(e) => {
                    check("{e}".contains("provideVulkan"), "no driver: {e}");
                    print("skip: no Vulkan loader to pass the fake driver's lookups on to");
                },
            }
            return;
        }
        let lib = lm;

        // the system's driver behind the fake: every Vulkan call the device
        // makes was looked up through the provider
        cells()[0] = core.bitcast<int>(lib.sym("vkGetInstanceProcAddr"));
        cells()[1] = 0;
        gfx.provideVulkan(fake);
        let dev = match gfx.headless({ backend: .Vulkan }) {
            Ok(d) => d,
            Err(e) => {
                print("skip: {e}");
                return;
            },
        };
        eprint("adapter: {dev.adapter()}");
        let lookups = cells()[1];
        check(lookups >= 10, "a device opened through the provider ({lookups} instance lookups)");
        var List<gfx.ColorVertex> vs = [];
        ref vs.push(gfx.ColorVertex { pos: vec3(-0.9, -0.8, 0.0), color: vec4(1.0, 0.0, 0.0, 1.0) });
        ref vs.push(gfx.ColorVertex { pos: vec3(0.7, -0.9, 0.0), color: vec4(0.0, 1.0, 0.0, 1.0) });
        ref vs.push(gfx.ColorVertex { pos: vec3(-0.6, 0.9, 0.0), color: vec4(0.0, 0.0, 1.0, 1.0) });

        // the triangle into a render target: what the memory surface should get
        let rt = dev.image({ width: W, height: H, format: .Rgba8, renderTarget: true }).expect("render target");
        let pip = dev.pipeline({ vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8 }).expect("pipeline");
        let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
        let bind = dev.bindings({ vertex: [vb] }).expect("bindings");
        check(dev.beginPass({ color: rt, clear: gfx.rgba(0.0, 0.0, 0.0, 1.0) }), "a pass into a render target");
        triangle(dev, pip, bind);
        dev.commit();
        let want = dev.readImage(rt).expect("readImage");
        var lit = 0;
        for i in 0..W * H { if want[i * 4] > 0 || want[i * 4 + 1] > 0 || want[i * 4 + 2] > 0 { lit += 1; } }
        check(lit > 8 && lit < W * H, "the triangle covers {lit} of {W * H} pixels");
        dev.close();

        // a memory surface, through the provider too: frames land in memory
        let px = mem.alloc<u8>(W * H * 4);
        defer mem.free(px);
        for i in 0..W * H * 4 { px[i] = u8(7); }
        let pd = match gfx.openPixels(px, W, H, { backend: .Vulkan }) {
            Ok(d) => d,
            Err(e) => {
                check(false, "openPixels: {e}");
                return;
            },
        };
        let fmt = pd.swapchainFormat();
        check(fmt == gfx.PixelFormat.Bgra8, "openPixels' memory is B, G, R, A ({fmt})");
        // two frames, one per frame in flight: a clear, then the triangle
        check(pd.beginPass({ clear: gfx.rgb(1.0, 0.5, 0.25) }), "a pass into the memory surface");
        pd.endPass();
        pd.commit();
        var cleared = true;
        for i in 0..W * H {
            let b = int(px[i * 4]);
            let g = int(px[i * 4 + 1]);
            let r = int(px[i * 4 + 2]);
            if r != 255 || g < 127 || g > 128 || b < 63 || b > 64 || px[i * 4 + 3] != u8(255) { cleared = false; }
        }
        check(cleared, "commit copied the cleared frame into memory (first pixel {px[2]} {px[1]} {px[0]} {px[3]})");
        let pip2 = pd.pipeline({ vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs) }).expect("pipeline");
        let vb2 = pd.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
        let bind2 = pd.bindings({ vertex: [vb2] }).expect("bindings");
        check(pd.beginPass({ clear: gfx.rgba(0.0, 0.0, 0.0, 1.0) }), "a second frame");
        triangle(pd, pip2, bind2);
        pd.commit();
        var bad = 0;
        for i in 0..W * H {
            for k in 0..3 {
                let got = int(px[i * 4 + (2 - k)]);    // B, G, R in memory; R, G, B in the readback
                let w = int(want[i * 4 + k]);
                if got - w > 1 || w - got > 1 { bad += 1; }
            }
        }
        check(bad == 0, "the triangle's frame in memory matches the render target's pixels ({bad} channels off)");
        pd.close();
        gfx.withdrawVulkan();

        // an installable client driver with no loader at all, as on OSMX:
        // Mesa's lavapipe, where it is installed, through its
        // vk_icdGetInstanceProcAddr (the entry point a Venus client has)
        let im = dl.open("libvulkan_lvp.so");
        if im == null {
            print("note: no libvulkan_lvp.so here, so no driver without a loader was tried");
            return;
        }
        let icd = im;
        let negotiate = icd.sym("vk_icdNegotiateLoaderICDInterfaceVersion");
        if !mem.isNull(negotiate) {
            var u32 version = 5;
            let r = core.bitcast<extern c fn(*u32) : i32>(negotiate)(mem.addr(version));
            check(r == 0, "lavapipe negotiates loader interface {version}");
        }
        gfx.provideVulkan(core.bitcast<gfx.VkGetInstanceProcAddr>(icd.sym("vk_icdGetInstanceProcAddr")));
        let ld = match gfx.headless({ backend: .Vulkan }) {
            Ok(d) => d,
            Err(e) => {
                check(false, "a device on lavapipe's own entry point: {e}");
                return;
            },
        };
        let lrt = ld.image({ width: W, height: H, format: .Rgba8, renderTarget: true }).expect("render target");
        let lpip = ld.pipeline({ vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8 }).expect("pipeline");
        let lvb = ld.buffer({ usage: .Vertex, data: gfx.bytes(vs) }).expect("vertex buffer");
        let lbind = ld.bindings({ vertex: [lvb] }).expect("bindings");
        ld.beginPass({ color: lrt, clear: gfx.rgba(0.0, 0.0, 0.0, 1.0) });
        triangle(ld, lpip, lbind);
        ld.commit();
        let got = ld.readImage(lrt).expect("readImage");
        var off = 0;
        for i in 0..W * H * 4 { if int(got[i]) - int(want[i]) > 1 || int(want[i]) - int(got[i]) > 1 { off += 1; } }
        check(off == 0, "lavapipe with no loader ({ld.adapter()}) draws the same triangle ({off} channels off)");
        ld.close();
        gfx.withdrawVulkan();
    }
}
