// A std.ui frame for tests/gpu_test.go: its triangles' vertices in draw
// order, its draws (first vertex, vertex count and scissor rectangle), its
// atlas and the pixels std.ui's CPU renderer draws from them. The test
// draws the same frame through Vulkan with the pipeline state
// docs/graphics.md §5 asks of the renderer and compares the pixels.
import std.ui;
import std.gfx.image;
import std.window;

const W = 160;
const H = 140;

fn frame(ui.Ui gui, ref bool on, ref int n, ref str name) : ui.DrawData {
    gui.beginFrame(W, H);
    gui.label("Behind");
    if gui.beginWindow("GPU", ui.Rect.new(6.0, 10.0, 148.0, 122.0)) {
        gui.button("Draw");
        gui.sameLine();
        gui.checkbox("On", ref on);
        gui.sliderInt("N", ref n, 0, 10);
        gui.textField("Name", ref name);
        gui.label("scrolled out of view");
        gui.endWindow();
    }
    gui.endFrame()
}

fn main() {
    let gui = ui.new();
    var on = true;
    var n = 3;
    var name = "a longer name than fits";
    frame(gui, ref on, ref n, ref name);
    // edit the text field, so that its text is clipped and selected
    gui.mouseMove(30.0, 105.0);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
    frame(gui, ref on, ref n, ref name);
    gui.keyDown(window.Key.LeftShift);
    gui.key(window.Key.Home);
    gui.keyUp(window.Key.LeftShift);
    let d = frame(gui, ref on, ref n, ref name);

    print("frame:");
    print("{W} {H}");
    print("vertices:");
    for i in d.indices {
        let v = d.vertices[int(i)];
        print("{v.pos.x} {v.pos.y} {v.uv.x} {v.uv.y} {v.color.r} {v.color.g} {v.color.b} {v.color.a}");
    }
    print("draws:");
    for c in d.cmds {
        let x0 = max(int(c.clip.x.floor()), 0);
        let y0 = max(int(c.clip.y.floor()), 0);
        let x1 = min(int(c.clip.right().ceil()), W);
        let y1 = min(int(c.clip.bottom().ceil()), H);
        if x1 > x0 && y1 > y0 { print("{c.indexOffset} {c.indexCount} {x0} {y0} {x1 - x0} {y1 - y0}"); }
    }
    let a = gui.atlas();
    print("atlas:");
    print("{a.width} {a.height}");
    for y in 0..a.height {
        var b = StrBuf.new();
        for x in 0..a.width { ref b.write("{a.pixels[y * a.width + x]:02x}"); }
        print(b.str());
    }
    var img = image.Image.new(W, H);
    gui.render(d, ref img);
    print("cpu:");
    for y in 0..H {
        for x in 0..W {
            let c = img[x, y];
            print("{x} {y} {c.r} {c.g} {c.b} {c.a}");
        }
    }
}
