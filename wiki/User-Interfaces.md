# User interfaces

`std.ui` is an **immediate-mode GUI**, in the style of Dear ImGui, written
in Bismuth. There are no widget objects: the interface is ordinary code
that runs every frame, and each widget draws itself and tells you what
happened to it in the same call.

```bismuth
if gui.button("Save") { save(); }
gui.sliderInt("Volume", ref volume, 0, 100);    // changes volume while dragged
```

It suits what Bismuth is for: debug overlays, tools, editors and in-game
menus. It brings its own TrueType rasterizer and a built-in font, so it
needs nothing installed.

| | |
|---|---|
| Widgets | labels, buttons, checkboxes, int and float sliders, text fields, progress bars, collapsing headers, tree nodes, tables |
| Layout | lines, `sameLine`, columns, tables, scrolling regions, windows you drag, resize, collapse and scroll, overlays above them |
| Theming | colors, padding, corner rounding, outlines, soft or hard drop shadows, per widget with `pushTheme` |
| Your own widgets | `reserve` a place, `interact` with it, draw it: rounded rectangles, gradients, circles, lines, polygons, shadows, text |
| Text | TrueType fonts rasterized in Bismuth, UTF-8, a glyph atlas, DPI scaling |
| Output | vertices, indices and a few draw commands a frame, as Dear ImGui's `ImDrawData` |
| Drawing | on the GPU through `std.gfx` (`ui.gpu`: Vulkan, Direct3D 12 and 11, Metal), over your own scene; or on the CPU into an image, for tests and tools |

## A complete program

A to-do list. The mouse and keyboard are scripted here, so it runs
anywhere (it is also `tests/run/wiki_ui.bi`); below, the same interface
gets its input from a window instead.

```bismuth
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
```

```
[x] write the parser
[ ] test it
[ ] ship it
110 triangles in 3 draw commands
image checksum 477e965bf51cc48a
```

Things to notice:

- **`gui` is a handle.** `ui.new()` returns a `Ui` whose state lives on
  the heap, like a `Window`, so widget calls need no `ref` and the handle
  can be passed around by copy.
- **Values are yours.** `checkbox`, `sliderInt` and `textField` take your
  variable by `ref` and change it in place; they return `true` on the
  frame it changed. Nothing is copied into the GUI and synced back.
- **`##` in a label** hides the rest from display: `"##new"` is a text
  field with no label, and `"Delete##3"` shows "Delete".
- **`pushId`** separates widgets made in a loop. Ids are hashes of labels,
  unique within a window, tree node or table.
- **`beginWindow` returns false** while the window is collapsed. Call
  `endWindow` only when it returned true, as with `treeNode` and
  `treePop`.

## In a window

With a real window, the frame loop feeds `std.window`'s events to the GUI
and draws the frame it makes with `std.gfx`. `ui.gpu(dev)` holds what
that needs on one device (a pipeline, buffers that grow with the frames,
the font atlas as an image); each frame is uploaded before the pass and
drawn inside it, after whatever the pass draws first:

```bismuth
let w = window.open({ title: "tools", width: 960, height: 540 })?;
w.textInput(true);                                  // Text events for text fields
let dev = gfx.open(w)?;
let gui = ui.new();
var g = ui.gpu(dev)?;
var running = true;
while running {
    for e in w {
        match e {
            Close => { running = false; },
            Resize(width, height) => dev.resize(width, height),
            _ => {},
        }
        gui.feed(e);                                // mouse, keys, text, Resize
    }
    gui.beginFrame(dev.width(), dev.height());
    // ... the interface ...
    let frame = gui.endFrame();
    ref g.upload(gui, frame)?;                      // once a frame, before the pass
    if dev.beginPass({ clear: gfx.rgb(0.1, 0.1, 0.1) }) {
        var enc = dev.encoder();
        // ... the scene ...
        g.draw(ref enc, frame);                     // the GUI on top
        dev.endPass();
    }
    dev.commit();
}
ref g.destroy();
dev.close();
```

`g.draw` sets its pipeline and draws one command per scissor rectangle,
then leaves the scissor at the whole frame. For a render target instead
of the window, make it with that image's format: `ui.gpu(dev, .Rgba8)`.
[`examples/ui`](../examples/ui/main.bi) is a whole program.

## Layout

Items stack downwards in the current window, each on its own line, as
wide as it needs to be (sliders and text fields take the rest of the
line). From there:

| Call | Effect |
|---|---|
| `gui.sameLine()` | the next item goes to the right of the last one |
| `gui.nextItemWidth(w)` | the next slider or text field is `w` pixels wide |
| `gui.separator()`, `gui.spacing()` | a line across; a gap |
| `gui.columns(3)` ... `gui.endColumns()` | items fill three equal columns, row by row |
| `gui.beginTable("scores", ["Name", "Score"])` ... `gui.endTable()` | the same with a header row, cell padding, row stripes and borders |
| `gui.beginScroll("log", 120.0)` ... `gui.endScroll()` | a region 120 pixels tall whose content scrolls with the wheel and a scrollbar |
| `gui.treeNode("Details")` ... `gui.treePop()` | an opening node; its items are indented |
| `gui.collapsingHeader("Advanced")` | a full-width bar that shows or hides what follows |

Windows remember where the user put them: `beginWindow(title, rect)`
places a window at `rect` the first time, and after that its title bar
drags it, the arrow collapses it, the grip in its corner resizes it, a
click raises it, and the wheel or its scrollbar scrolls it.
`windowRect(title)` reads where it is.

## Text fields

A text field edits a copy of your string while it has focus and writes
every change back. It handles a click (placing the caret), dragging and
shift to select, the arrows (with ctrl, by word), Home and End, Backspace
and Delete, ctrl+A, typing over a selection, and UTF-8 throughout. Enter
or a click elsewhere ends editing; Escape puts the text back as it was;
Tab moves to the next field with its text selected.

On Linux under Wayland, `w.textInput(true)` makes the window send `Text`
events with what the keyboard layout and input method type. X11, Windows
and macOS send key events only for now, so typing works there once
`std.window` sends their text (see the [Roadmap](Roadmap.md)).

## Look and scale

`ui.Theme` holds the colors and metrics: `Theme.dark()` (the default,
Dear ImGui's colors) and `Theme.light()`, or any field changed in a
literal, `ui.Theme { fontSize: 18.0, padX: 8.0 }`. On a high-DPI display,
`ui.new(scale: 2.0)` or `gui.setScale(2.0)` doubles every metric and
rasterizes the font again at twice the size, so text stays sharp.

Besides colors, a theme has Dear ImGui's shape settings, all zero by
default (square, flat, no outlines):

| Field | Effect |
|---|---|
| `windowRounding`, `frameRounding`, `grabRounding`, `scrollbarRounding` | corner radius of windows; of buttons, fields, checkboxes, sliders, progress bars and headers; of slider handles; of scrollbars |
| `frameBorderSize`, `frameBorder` | an outline around every frame, and its color (`border` and `windowBorder` are a window's) |
| `windowShadowSize`, `windowShadowX`, `windowShadowY`, `windowShadow` | a drop shadow under windows: blur, offset and color. Blur 0 with an offset is a hard shadow |
| `buttonShadowSize`, `buttonShadowX`, `buttonShadowY`, `buttonShadow` | the same under buttons and collapsing headers |
| `titleText` | a window title's color |

```bismuth
let rounded = ui.Theme {
    windowRounding: 8.0, frameRounding: 5.0, grabRounding: 4.0,
    windowShadowSize: 18.0, windowShadowY: 6.0, windowShadow: ui.hex(0x000000, 0.55),
    button: ui.hex(0x2b3248), buttonHover: ui.hex(0x363e58), check: ui.hex(0x6f8fe6),
};
let gui = ui.new(theme: rounded);
```

`ui.hex(0xRRGGBB, alpha)` writes a color, and `ui.mixColor(a, b, t)` and
`ui.withAlpha(c, a)` derive one from another, so a theme can be built
from a few base colors.

To restyle part of a frame, push a changed copy of the theme and pop it
after: the copy is in the context's scale, as `gui.theme()` returns it.

```bismuth
var danger = gui.theme();
danger.button = ui.hex(0xa84e71);
gui.pushTheme(danger);
if gui.button("Delete") { remove(); }
gui.popTheme();
```

## Your own widgets

The built-in widgets are made of three steps you can use too: place an
item in the layout, ask what the mouse did to it, and draw it. A widget
of your own is a function:

```bismuth
// toggle is a switch with a knob that slides across
fn toggle(ui.Ui gui, str label, ref bool on) : bool {
    let h = f32(gui.lineHeight());
    let r = gui.reserve(2.0 * h + 8.0 + gui.measure(label), h);   // its place in the layout
    let it = gui.interact(label, r);                                // hovered, pressed, held, clicked
    if it.clicked { on = !on; }
    let track = ui.Rect.new(r.x, r.y, 2.0 * h, h);
    gui.fillRect(track, on ? ui.hex(0x2a9d8f) : ui.hex(0x3a4260), rounding: h * 0.5);
    let knob = vec2(on ? track.right() - h * 0.5 : track.x + h * 0.5, r.y + h * 0.5);
    gui.shadow(ui.Rect.new(knob.x - h * 0.4, knob.y - h * 0.4, h * 0.8, h * 0.8), ui.hex(0x000000, 0.3), blur: 4.0, dy: 1.0, rounding: h * 0.4);
    gui.fillCircle(knob, h * 0.4, ui.hex(0xffffff));
    gui.drawText(track.right() + 8.0, r.y, label, gui.theme().text);
    it.clicked
}
```

| Call | Does |
|---|---|
| `gui.reserve(w, h) : Rect` | places an item `w` by `h` (`w <= 0`: the rest of the line), after the last one or beside it with `sameLine` |
| `gui.interact(label, rect) : Interaction` | `hovered`, `pressed` (went down on it), `held`, `clicked` (released over it); only the top window's items under the mouse are hovered |
| `gui.isVisible(rect)`, `gui.isHovered(rect)`, `gui.contentRect()` | whether it shows; whether the mouse is over it; where items are being laid out |
| `gui.mousePos()`, `gui.isMouseDown(b)`, `gui.isMousePressed(b)`, `gui.isMouseReleased(b)` | the mouse |
| `gui.fillRect(r, c, rounding, corners)`, `gui.strokeRect(r, c, rounding, thickness, corners)` | rounded rectangles and outlines; `ui.Corners.top()`, `.bottom()`, `.left()`, `.right()`, `.all()` or any mix picks the rounded corners |
| `gui.fillRectGradient(r, from, to, horizontal, rounding, corners)` | a vertical or horizontal gradient |
| `gui.fillCircle(c, radius, col)`, `gui.strokeCircle(c, radius, col, thickness)` | circles |
| `gui.line(a, b, c, thickness)`, `gui.polyline(points, c, thickness, closed)`, `gui.fillConvex(points, c)`, `gui.fillTriangle(a, b, c, col)` | lines and polygons |
| `gui.shadow(r, c, blur, dx, dy, rounding, spread, hollow)` | a soft drop shadow for a box (blur 0: a hard one); draw it before the box |
| `gui.drawText(x, y, text, c)`, `gui.measure(text)`, `gui.lineHeight()` | text |
| `gui.pushClip(r)` / `gui.popClip()` | draw only inside `r` |

Everything draws into the current window (or the background, or an
overlay), on top of what is there, clipped to it. Edges are
anti-aliased the way Dear ImGui's are, with a one-pixel fringe that fades
out, and a rectangle with no rounding stays an exact quad. Shapes go into
the same `DrawData` as the widgets, so `ui.gpu` draws them on the GPU too.

### Overlays: tooltips, dropdowns, popups

`gui.beginOverlay(label, rect, input)` ... `gui.endOverlay()` draws above
every window. An overlay has no chrome: draw it and place items in it as
anywhere else. With `input`, the default, it takes the mouse over `rect`
ahead of the windows under it, so a dropdown's items can be clicked; a
tooltip passes `input: false` so the mouse still reaches what is under
it. Begin it on each frame it should show:

```bismuth
if gui.itemHovered() {
    let m = gui.mousePos();
    let r = ui.Rect.new(m.x + 12.0, m.y + 18.0, gui.measure(tip) + 16.0, f32(gui.lineHeight()) + 8.0);
    gui.beginOverlay("##tooltip", r, input: false);
    gui.shadow(r, ui.hex(0x000000, 0.4), blur: 10.0, dy: 3.0, rounding: 6.0);
    gui.fillRect(r, gui.theme().windowBg, rounding: 6.0);
    gui.drawText(r.x + 8.0, r.y + 4.0, tip, gui.theme().text);
    gui.endOverlay();
}
```

[`samples/editor_chrome.bi`](../samples/editor_chrome.bi) builds an
editor's chrome this way, the parts of Claymore's interface: centred mode
tabs, a tool strip with drawn icons and tooltips, panel headers, a
dropdown, toggle switches and a status bar. Its own `Look` struct draws
them three ways: rounded and dark with soft shadows, pixel-art stickers
with notched corners and hard shadows, and soft pills with gradients.

The built-in font is a Latin subset of Instrument Sans (SIL Open Font
License). `ui.withFont(fs.read("font.ttf")?)` uses any TrueType font
instead; `.otf` fonts with CFF outlines are not read yet.

## What a frame becomes

`endFrame()` returns a `DrawData`:

- `vertices`: `gfx.UiVertex` values, a pixel position, an atlas uv and an
  `Rgba8` color: 20 bytes each, the layout `std.gfx`'s `uiVs` shader reads.
- `indices`: 32-bit, three per triangle.
- `cmds`: each draws `indexCount` indices from `indexOffset` with one
  scissor rectangle (`clip`). Shapes and text both sample the font atlas
  (shapes its white texel), so the commands only change where the clip
  does: a window adds two or three.
- `atlasWidth`, `atlasHeight`, `atlasVersion`: the atlas to sample, and
  when to upload it again; `gui.atlas()` has its pixels.

`gui.render(frame, ref img)` draws it into a `std.gfx.image` the way a GPU
does: it runs `uiVs` and `uiFs` on the CPU, with the GPU's fill rules,
scissor rectangles and alpha blending. The tests compare its pixels, so
how a GUI looks is checked on every platform without a GPU, and
`tests/gpu/uidraw.bi` checks that `ui.gpu` draws the same pixels on a
GPU. Shapes put their vertices on the 1/16-pixel grid every GPU
rasterizes on, so anti-aliased edges come out the same everywhere.

## Testing a GUI

Because input can come from calls as well as events, a test can drive the
interface frame by frame, as the program above does: `mouseMove`,
`mouseDown`, `mouseUp`, `wheel`, `key`, `keyDown`/`keyUp` for held keys
such as shift, and `typeText`. `itemRect()` says where the last widget
went, `hotId()`, `activeId()` and `focusId()` which widget is under the
mouse, held down or being edited (compare with `gui.id(label)`), and
`DrawData.checksum()` and `ui.imageChecksum(img)` pin what was drawn.

## Not there yet

- Text input events outside Wayland, IME composition (preedit), the
  clipboard, mouse cursor shapes.
- Kerning, images inside the GUI, keyboard navigation beyond Tab,
  built-in menus, combo boxes, tab bars and tooltips (your own are
  overlays and custom widgets, as in `samples/editor_chrome.bi`), docking.
- An accessibility tree for screen readers.

The [standard library reference](../docs/stdlib.md#ui) lists the whole
API.
