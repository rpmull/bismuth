// An immediate-mode GUI with std.ui: the interface is code that runs every
// frame, and each widget reports what happened to it as it draws. Here the
// mouse and keyboard are scripted and the frame is drawn on the CPU and
// printed as text; a game feeds its window's events and draws on the GPU.
//
//   bic run gui.bi
import std.ui;
import std.gfx.image;
import std.window;

struct Settings {
    int volume = 50;
    bool muted = false;
    str name = "player";
    int saves = 0;
}

// frame runs the interface once; at gets where each widget went
fn frame(ui.Ui gui, ref Settings s, ref List<ui.Rect> at) : ui.DrawData {
    gui.beginFrame(240, 160);
    ref at.clear();
    if gui.beginWindow("Settings", ui.Rect.new(0.0, 0.0, 240.0, 160.0)) {
        gui.sliderInt("Volume", ref s.volume, 0, 100);
        ref at.push(gui.itemRect());
        gui.checkbox("Muted", ref s.muted);
        ref at.push(gui.itemRect());
        gui.textField("Name", ref s.name);
        ref at.push(gui.itemRect());
        if gui.button("Save") { s.saves += 1; }
        ref at.push(gui.itemRect());
        gui.endWindow();
    }
    gui.endFrame()
}

fn click(ui.Ui gui, ui.Rect r, f32 dx) {
    gui.mouseMove(r.x + dx, r.y + r.h * 0.5);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
}

fn main() {
    let gui = ui.new();
    var s = Settings {};
    var at = List<ui.Rect>();
    frame(gui, ref s, ref at);

    click(gui, at[0], 40.0);    // near the slider's left end
    frame(gui, ref s, ref at);
    click(gui, at[1], 8.0);
    frame(gui, ref s, ref at);
    click(gui, at[2], 150.0);   // after the text: the caret goes to its end
    gui.key(window.Key.Backspace);
    gui.typeText("ONE");
    frame(gui, ref s, ref at);
    click(gui, at[3], 8.0);
    let d = frame(gui, ref s, ref at);
    print("volume {s.volume}, muted {s.muted}, name {s.name}, saved {s.saves} time(s)");
    print("the frame: {d.vertices.len()} vertices, {d.triangleCount()} triangles, {d.cmds.len()} draw commands");

    // draw it on the CPU, as the GPU will (the same shaders, std.gfx's uiVs and uiFs)
    var img = image.Image.new(240, 160);
    gui.render(d, ref img);
    let b = at[3];
    let c = img[int(b.x) + 2, int(b.y) + 2];
    print("the Save button's color: {c.r}, {c.g}, {c.b}; image checksum {img.checksum():x}");
}
