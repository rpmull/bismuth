// Drawing frames through std.gfx, as docs/graphics.md §5 describes: one
// pipeline from gfx.uiVs and gfx.uiFs (alpha blending, no culling), the
// frame's vertices and indices in dynamic buffers that grow with it, the
// font atlas as an RGBA8 image (uploaded again when it changes), a
// nearest-texel sampler, and one drawIndexed per command with its scissor
// rectangle. The CPU renderer (cpu.bi) follows the same rules, so the two
// draw the same pixels.
//
//     let dev = gfx.open(w)?;
//     var g = ui.gpu(dev)?;
//     ...
//     let frame = gui.endFrame();
//     ref g.upload(gui, frame)?;                 // before the pass
//     if dev.beginPass({ clear: gfx.rgb(0.1, 0.1, 0.1) }) {
//         var enc = dev.encoder();
//         // ... the scene ...
//         g.draw(ref enc, frame);                // the GUI on top
//         dev.endPass();
//     }
//     dev.commit();

// Gpu is what drawing frames with one gfx device needs. Make it once with
// gpu(), upload each frame before its pass and draw it inside, and
// destroy it before the device closes.
struct Gpu {
    priv gfx.Device dev;
    priv gfx.Pipeline pipeline;
    priv gfx.Sampler sampler;
    priv gfx.Buffer vb = gfx.Buffer {};
    priv int vbSize = 0;
    priv gfx.Buffer ib = gfx.Buffer {};
    priv int ibSize = 0;
    priv gfx.Image atlas = gfx.Image {};
    priv int atlasW = 0;
    priv int atlasH = 0;
    priv int atlasVersion = -1;
    priv gfx.Bindings bind = gfx.Bindings {};
    priv bool stale = true;     // the bindings name objects that were replaced
}

// gpu prepares to draw frames with dev: into its window (format Default),
// or into render target images of format.
fn gpu(gfx.Device dev, gfx.PixelFormat format = gfx.PixelFormat.Default) : Gpu ! gfx.GfxError {
    let pip = dev.pipeline({
        vertex: core.shader(gfx.uiVs), fragment: core.shader(gfx.uiFs),
        blend: .Alpha, cull: .None, colorFormat: format,
    })?;
    let smp = match dev.sampler({ filter: .Nearest, wrap: .Clamp }) {
        Ok(s) => s,
        Err(e) => {
            dev.destroyPipeline(pip);
            return e;
        },
    };
    Gpu { dev: dev, pipeline: pip, sampler: smp }
}

// bufferSize is room for n bytes, in powers of two from 64 KiB, so a
// buffer is replaced only a few times as frames grow.
priv fn bufferSize(int n) : int {
    var s = 65536;
    while s < n { s *= 2; }
    s
}

impl Gpu {
    // upload sends a frame to the GPU: its vertices and indices, and the
    // font atlas when text added glyphs to it. Call it once a frame, with
    // the Ui the frame came from, before beginPass.
    fn upload(ref self, Ui gui, view DrawData d) : void ! gfx.GfxError {
        if d.atlasVersion != self.atlasVersion || !self.atlas.valid() {
            let a = gui.atlas();
            let px = a.rgba();
            if self.atlas.valid() && a.width == self.atlasW && a.height == self.atlasH {
                self.dev.updateImage(self.atlas, gfx.bytes(px));
            } else {
                // the atlas grew: a new image of its size
                if self.atlas.valid() { self.dev.destroyImage(self.atlas); }
                self.atlas = gfx.Image {};
                self.atlas = self.dev.image({ width: a.width, height: a.height, format: .Rgba8, data: gfx.bytes(px) })?;
                self.atlasW = a.width;
                self.atlasH = a.height;
                self.stale = true;
            }
            self.atlasVersion = d.atlasVersion;
        }
        let vbytes = d.vertices.len() * sizeof(gfx.UiVertex);
        let ibytes = d.indices.len() * 4;
        if vbytes > self.vbSize {
            if self.vb.valid() { self.dev.destroyBuffer(self.vb); }
            self.vb = gfx.Buffer {};
            let size = bufferSize(vbytes);
            self.vb = self.dev.buffer({ usage: .Vertex, size: size, dynamic: true })?;
            self.vbSize = size;
            self.stale = true;
        }
        if ibytes > self.ibSize {
            if self.ib.valid() { self.dev.destroyBuffer(self.ib); }
            self.ib = gfx.Buffer {};
            let size = bufferSize(ibytes);
            self.ib = self.dev.buffer({ usage: .Index, size: size, dynamic: true })?;
            self.ibSize = size;
            self.stale = true;
        }
        if self.stale && self.vb.valid() && self.ib.valid() && self.atlas.valid() {
            if self.bind.valid() { self.dev.destroyBindings(self.bind); }
            self.bind = gfx.Bindings {};
            self.bind = self.dev.bindings({ vertex: [self.vb], index: self.ib, images: [self.atlas], samplers: [self.sampler] })?;
            self.stale = false;
        }
        if vbytes > 0 { self.dev.update(self.vb, gfx.bytes(d.vertices)); }
        if ibytes > 0 { self.dev.update(self.ib, gfx.bytes(d.indices)); }
    }

    // draw records an uploaded frame into an encoder of the open pass, over
    // what the pass has drawn so far: one draw per command, each with its
    // scissor rectangle. The frame's width and height map to the whole
    // target. It leaves the scissor at the whole frame.
    fn draw(view self, ref gfx.Encoder enc, view DrawData d) {
        if !self.bind.valid() || d.indices.len() == 0 { return; }
        ref enc.setPipeline(self.pipeline);
        ref enc.setBindings(self.bind);
        ref enc.setUniforms(0, gfx.UiUniforms.forScreen(f32(d.width), f32(d.height)));
        for c in d.cmds {
            // the clip in whole pixels inside the frame, as the CPU renderer takes it
            let x0 = max(int(c.clip.x.floor()), 0);
            let y0 = max(int(c.clip.y.floor()), 0);
            let x1 = min(int(c.clip.right().ceil()), d.width);
            let y1 = min(int(c.clip.bottom().ceil()), d.height);
            if x0 >= x1 || y0 >= y1 || c.indexCount == 0 { continue; }
            ref enc.setScissor(gfx.Rect { x: x0, y: y0, w: x1 - x0, h: y1 - y0 });
            ref enc.drawIndexed(c.indexCount, firstIndex: c.indexOffset);
        }
        ref enc.setScissor(gfx.Rect { x: 0, y: 0, w: d.width, h: d.height });
    }

    // destroy frees the GPU objects; the Gpu can't draw after it.
    fn destroy(ref self) {
        if self.bind.valid() { self.dev.destroyBindings(self.bind); }
        if self.vb.valid() { self.dev.destroyBuffer(self.vb); }
        if self.ib.valid() { self.dev.destroyBuffer(self.ib); }
        if self.atlas.valid() { self.dev.destroyImage(self.atlas); }
        self.dev.destroySampler(self.sampler);
        self.dev.destroyPipeline(self.pipeline);
        self.bind = gfx.Bindings {};
        self.vb = gfx.Buffer {};
        self.ib = gfx.Buffer {};
        self.atlas = gfx.Image {};
        self.vbSize = 0;
        self.ibSize = 0;
        self.atlasVersion = -1;
    }
}
