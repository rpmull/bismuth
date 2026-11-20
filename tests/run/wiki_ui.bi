// The complete program of wiki/User-Interfaces.md: keep the two in step,
// so the page's code is known to run as printed.

import std.ui;
import std.gfx.image;
import std.window;

struct Todo {
    str text;
    bool done = false;
}

struct App {
    List<Todo> todos;
    str entry = "";
    // where the widgets went, for the scripted clicks below
    ui.Rect field = ui.Rect.new(0.0, 0.0, 0.0, 0.0);
    ui.Rect add = ui.Rect.new(0.0, 0.0, 0.0, 0.0);
    List<ui.Rect> boxes;
}

// frame is the whole interface. It runs every frame: there are no widget
// objects to create, update or destroy.
fn frame(ui.Ui gui, ref App app) : ui.DrawData {
    gui.beginFrame(320, 200);
    if gui.beginWindow("Todo", ui.Rect.new(10.0, 10.0, 300.0, 180.0)) {
        gui.nextItemWidth(200.0);
        gui.textField("##new", ref app.entry);
        app.field = gui.itemRect();
        gui.sameLine();
        if gui.button("Add") && !app.entry.isEmpty() {
            ref app.todos.push(Todo { text: app.entry });
            app.entry = "";
        }
        app.add = gui.itemRect();
        gui.separator();
        ref app.boxes.clear();
        for i in 0..app.todos.len() {
            gui.pushId("{i}");                 // the same label twice is fine
            gui.checkbox(app.todos[i].text, ref app.todos[i].done);
            ref app.boxes.push(gui.itemRect());
            gui.popId();
        }
        let left = app.todos.countWhere(t => !t.done);
        gui.label("{left} of {app.todos.len()} left");
        gui.endWindow();
    }
    gui.endFrame()
}

fn click(ui.Ui gui, ui.Rect r) {
    gui.mouseMove(r.x + r.w * 0.5, r.y + r.h * 0.5);
    gui.mouseDown(window.MouseButton.Left);
    gui.mouseUp(window.MouseButton.Left);
}

fn main() {
    let gui = ui.new();
    var app = App { todos: [Todo { text: "write the parser" }, Todo { text: "test it" }], boxes: [] };
    frame(gui, ref app);                       // the first frame places everything

    click(gui, app.field);                     // focus the field and type
    gui.typeText("ship it");
    frame(gui, ref app);
    click(gui, app.add);
    frame(gui, ref app);
    click(gui, app.boxes[0]);                  // tick the first item
    let d = frame(gui, ref app);

    for t in app.todos { print("[{t.done ? "x" : " "}] {t.text}"); }
    print("{d.triangleCount()} triangles in {d.cmds.len()} draw commands");
    var img = image.Image.new(320, 200);
    gui.render(d, ref img);                    // on the CPU; img.savePpm("todo.ppm") to look at it
    print("image checksum {img.checksum():x}");
}
