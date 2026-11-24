// std.ui drawn through std.gfx (ui.gpu) on a headless device, for
// tests/rt_gpu.bi: each frame is drawn by the GPU and by the CPU
// renderer and their pixels compared, printing "ok <what>" or
// "FAIL <what>". The frames have windows with rounded corners and soft
// shadows, an overlay, clipped and scrolled text, anti-aliased shapes and
// gradients; the second adds glyphs (the atlas is uploaded again) and
// many more triangles (the buffers grow); the third is drawn over a
// scene already in the pass; the fourth shows a texture of the program's
// (image, drawImage with uvs and a tint, bilinear) beside text, and the
// render target the third frame was drawn into. It prints "skip: ..."
// where no backend opens.
import std.gfx;
import std.gfx.image;
import std.ui;
import std.window;

const W = 240;
const H = 180;

fn frame(ui.Ui gui, int n, ref bool on, ref int v) : ui.DrawData {
    gui.beginFrame(W, H);
    gui.fillRectGradient(ui.Rect.new(0.0, 0.0, f32(W), f32(H)), ui.hex(0x1c2030), ui.hex(0x0f111a));
    gui.label("behind");
    if gui.beginWindow("GPU", ui.Rect.new(10.0, 14.0, 150.0, 150.0)) {
        gui.button("Draw");
        gui.sameLine();
        gui.checkbox("On", ref on);
        gui.sliderInt("N", ref v, 0, 10);
        gui.progressBar(0.6);
        if n >= 2 {
            // glyphs no frame has used yet, and lines past the bottom
            gui.label("Quartz jinx: 0123456789 {n}");
            for i in 0..40 { gui.label("row {i} of many"); }
        }
        gui.endWindow();
    }
    let r = ui.Rect.new(150.0, 30.0, 80.0, 60.0);
    gui.beginOverlay("pop", r);
    gui.shadow(r, ui.hex(0x000000, 0.6), blur: 12.0, dy: 4.0, rounding: 10.0);
    gui.fillRect(r, ui.hex(0x2b3248), rounding: 10.0);
    gui.strokeRect(r, ui.hex(0x6f8fe6), rounding: 10.0, thickness: 1.5);
    gui.fillCircle(vec2(175.0, 60.0), 12.0, ui.hex(0xde839c));
    gui.line(vec2(195.0, 45.0), vec2(220.0, 75.0), ui.hex(0xffffff), 2.0);
    gui.drawText(160.0, 72.0, "menu", ui.hex(0xe4e7f5));
    gui.endOverlay();
    gui.endFrame()
}

// gradient is a 16x16 texture: red across, green down.
fn gradient() : image.Image {
    var img = image.Image.new(16, 16);
    for y in 0..16 {
        for x in 0..16 { img[x, y] = image.Color { r: u8(x * 16 + 8), g: u8(y * 16 + 8), b: 128, a: 255 }; }
    }
    img
}

fn rgbaBytes(view image.Image img) : List<u8> {
    var out = List<u8>.withCapacity(img.w * img.h * 4);
    for y in 0..img.h {
        for x in 0..img.w {
            let c = img[x, y];
            ref out.push(c.r);
            ref out.push(c.g);
            ref out.push(c.b);
            ref out.push(c.a);
        }
    }
    out
}

fn imageFrame(ui.Ui gui) : ui.DrawData {
    gui.beginFrame(W, H);
    if gui.beginWindow("Images", ui.Rect.new(8.0, 8.0, 220.0, 160.0)) {
        gui.image(1, 64.0, 64.0);
        gui.sameLine();
        gui.label("text between");
        gui.sameLine();
        gui.image(2, 60.0, 45.0, border: ui.hex(0xffffff));
        gui.endWindow();
    }
    gui.drawImage(1, ui.Rect.new(150.0, 120.0, 70.0, 40.0), vec2(0.25, 0.25), vec2(0.75, 0.5), ui.hex(0xffc080));
    gui.endFrame()
}

fn cpuPixels(ui.Ui gui, view ui.DrawData d, image.Color bg, view Map<int, image.Image> textures = Map<int, image.Image>()) : image.Image {
    var img = image.Image.new(W, H);
    for y in 0..H {
        for x in 0..W { img[x, y] = bg; }
    }
    gui.renderWith(d, textures, ref img);
    img
}

// compare prints whether the GPU's pixels are the CPU's, to within two
// steps of a channel: each blend may round a step differently, and where
// an outline's anti-aliased corner lies over a frame's, two translucent
// edges blend into one pixel. (An edge in the wrong place is off by far
// more: shape vertices sit on the 1/16-pixel grid so it can't be.)
fn compare(str what, view image.Image cpu, view List<u8> gpu) {
    var worst = 0;
    var off = 0;
    for y in 0..H {
        for x in 0..W {
            let c = cpu[x, y];
            let i = (y * W + x) * 4;
            let d = max(max((int(c.r) - int(gpu[i])).abs(), (int(c.g) - int(gpu[i + 1])).abs()), (int(c.b) - int(gpu[i + 2])).abs());
            if d > 2 { off += 1; }
            worst = max(worst, d);
        }
    }
    if off == 0 {
        print("ok {what} (largest channel difference {worst})");
    } else {
        print("FAIL {what} ({off} pixels off by more than 2, the largest by {worst})");
    }
}

fn main() {
    let dev = match gfx.headless() {
        Ok(d) => d,
        Err(e) => {
            print("skip: {e}");
            return;
        },
    };
    eprint("adapter: {dev.adapter()}");
    let theme = ui.Theme {
        windowRounding: 8.0, frameRounding: 5.0, grabRounding: 4.0,
        windowShadowSize: 16.0, windowShadowY: 5.0, windowShadow: ui.hex(0x000000, 0.6),
        frameBorderSize: 1.0,
    };
    let gui = ui.new(theme: theme);
    var g = ui.gpu(dev, gfx.PixelFormat.Rgba8).expect("ui.gpu");
    let rt = dev.image({ width: W, height: H, format: .Rgba8, renderTarget: true }).expect("render target");
    var on = true;
    var v = 4;
    let bg = image.Color.new(0, 0, 0);

    for n in 1..4 {
        let d = frame(gui, n, ref on, ref v);
        (ref g.upload(gui, d)).expect("upload");
        if !dev.beginPass({ color: rt, clear: gfx.rgba(0.0, 0.0, 0.0, 1.0) }) { panic("beginPass"); }
        var enc = dev.encoder();
        var cpuBg = bg;
        if n == 3 {
            // a scene first: the GUI draws over it in the same pass
            let scene = dev.pipeline({ vertex: core.shader(gfx.colorVs), fragment: core.shader(gfx.colorFs), colorFormat: .Rgba8 }).expect("scene");
            var tri = List<gfx.ColorVertex>();
            ref tri.push(gfx.ColorVertex { pos: vec3(-3.0, -1.0, 0.0), color: vec4(0.2, 0.4, 0.2, 1.0) });
            ref tri.push(gfx.ColorVertex { pos: vec3(1.0, -1.0, 0.0), color: vec4(0.2, 0.4, 0.2, 1.0) });
            ref tri.push(gfx.ColorVertex { pos: vec3(1.0, 3.0, 0.0), color: vec4(0.2, 0.4, 0.2, 1.0) });
            let vb = dev.buffer({ usage: .Vertex, data: gfx.bytes(tri) }).expect("scene buffer");
            ref enc.setPipeline(scene);
            ref enc.setBindings(dev.bindings({ vertex: [vb] }).expect("scene bindings"));
            ref enc.setUniforms(0, gfx.Transform { mvp: mat4.identity() });
            ref enc.draw(0, 3);
            cpuBg = image.Color.new(51, 102, 51);
        }
        g.draw(ref enc, d);
        dev.endPass();
        dev.commit();
        let px = dev.readImage(rt).expect("readImage");
        let what = match n {
            1 => "a frame: windows, shadows, an overlay, shapes and text",
            2 => "new glyphs and a bigger frame: the atlas and buffers grow",
            _ => "over a scene drawn first in the same pass",
        };
        compare(what, cpuPixels(gui, d, cpuBg), px);
        if n == 2 { print("  {d.triangleCount()} triangles in {d.cmds.len()} draws"); }
    }
    // the program's images: a texture, and the render target frame 3 drew
    let grad = gradient();
    let tex = dev.image({ width: 16, height: 16, format: .Rgba8, data: gfx.bytes(rgbaBytes(grad)) }).expect("texture");
    let last = dev.readImage(rt).expect("readImage");
    var shot = image.Image.new(W, H);
    for y in 0..H {
        for x in 0..W {
            let i = (y * W + x) * 4;
            shot[x, y] = image.Color { r: last[i], g: last[i + 1], b: last[i + 2], a: last[i + 3] };
        }
    }
    let rt2 = dev.image({ width: W, height: H, format: .Rgba8, renderTarget: true }).expect("second target");
    ref g.setTexture(1, tex);
    ref g.setTexture(2, rt);
    let d = imageFrame(gui);
    (ref g.upload(gui, d)).expect("upload");
    if !dev.beginPass({ color: rt2, clear: gfx.rgba(0.0, 0.0, 0.0, 1.0) }) { panic("beginPass"); }
    var enc = dev.encoder();
    g.draw(ref enc, d);
    dev.endPass();
    dev.commit();
    var m = Map<int, image.Image>();
    ref m.set(1, grad);
    ref m.set(2, shot);
    compare("a texture and a render target in the GUI, with uvs and a tint", cpuPixels(gui, d, bg, m), dev.readImage(rt2).expect("readImage"));
    ref g.destroy();
    dev.close();
}
