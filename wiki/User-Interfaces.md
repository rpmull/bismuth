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
| Layout | lines, `sameLine`, columns, tables, scrolling regions, windows you drag, resize, collapse and scroll |
| Text | TrueType fonts rasterized in Bismuth, UTF-8, a glyph atlas, DPI scaling |
| Output | vertices, indices and a few draw commands a frame, as Dear ImGui's `ImDrawData` |
| Drawing | on the CPU into an image today; on the GPU once `std.gfx` draws ([Roadmap](Roadmap.md)) |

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
and draws the result. Until the renderer can draw triangles (renderer
slice 2), `render` draws on the CPU; a game blits that image or waits for
the GPU path, which takes the same `DrawData`.

```bismuth
let w = window.open({ title: "tools", width: 960, height: 540 })?;
w.textInput(true);                                  // Text events for text fields
let gui = ui.new();
var running = true;
while running {
    for e in w {
        match e {
            Close => { running = false; },
            _ => {},
        }
        gui.feed(e);                                // mouse, keys, text, Resize
    }
    gui.beginFrame(w.width(), w.height());
    // ... the interface ...
    let frame = gui.endFrame();
    // draw frame: vertices, indices, frame.cmds with their scissor rectangles
}
```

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

### Themes from Claymore

The editor theming of [Claymore](https://git.philab.io/ryan/claymore)
works here too: a theme is a **palette** of a few colours, drawn in an
**appearance**.

```bismuth
let gui = ui.new(theme: ui.Theme.claymore());     // Claymore's default: Midnight with Cobalt

// Pyxra's cozy look: cream paper, rose accent, pixel stickers
let cozy = ui.Theme.claymore(ui.PixelTheme.Cream, ui.Accent.Rose,
                             ui.Appearance.fromPreset(ui.Preset.Pixel));
gui.setTheme(cozy);

// your own palette: give the core colours, the rest is derived
let mine = ui.Palette {
    accent: ui.hex(0xe4a47c), accentSoft: ui.hex(0xa86747), accentMuted: ui.hex(0x754d3d),
    bg00: ui.hex(0x101010), bg0: ui.hex(0x181818), bg1: ui.hex(0x202020),
    bg2: ui.hex(0x2a2a2a), bg3: ui.hex(0x444444),
    text: ui.hex(0xeeeeee), textDim: ui.hex(0x999999), warning: ui.hex(0xf0c070),
};
gui.setTheme(ui.Theme.fromPalette(mine, ui.Appearance { controls: ui.ControlStyle.Outlined }));
```

| | |
|---|---|
| Base themes | `ui.PixelTheme`: Frost, Cream, Pastel (light); Steel, Cobalt, Cocoa, Fjord, Slate, Deep Sea, Midnight, Obsidian (dark). `id()`, `name()`, `isDark()`, `swatch()`, `fromId(id)`, `all()` |
| Accents | `ui.Accent`: Cobalt, Blue, Mint, Rose, Violet, Peach, Ice, Teal, Seafoam, Indigo. `id()`, `name()`, `swatch()`, `fromId(id)`, `all()` |
| Palettes | `ui.Palette`: `pixel(theme, accent)`, `claymore()`, `graphite()`, `solarized()`, `medieval()`, or your own; `resolved()` fills in the pixel-chrome colours left at zero alpha |
| Appearance | `ui.Appearance { controls, windows, density }`: `ui.ControlStyle` Soft, Outlined, Flat, Underlined, Pixel; `ui.WindowStyle` Soft, Glass, Outline, Flat, HardShadow; `ui.Density` Compact, Comfortable, Spacious |
| Presets | `ui.Appearance.fromPreset(ui.Preset.X)`: Modern (the default), Studio, Minimal, Soft, Floating, Blueprint, Pixel; `appearance.preset()` names the one it equals, or null |
| Theme | `ui.Theme.claymore(theme, accent, look)`, `ui.Theme.fromPalette(palette, look)`; the theme's `accent`, `warning` and `danger` colour your own labels |

Every enum saves by the same id string Claymore uses (`"deepsea"`,
`"rose"`, `"pixel"`, `"hard"`), so a setting moves between the two.
`fromPalette` follows Claymore's `Clay_ApplyEditorStyle`: the same
colour mixes, and its 16-pixel design metrics, at scale 1.

The **Pixel** controls are Claymore's "sticker" frames: a 1-pixel outline
with notched corners, a 1-pixel highlight inside the top of raised
controls (an inner shadow in fields and pressed buttons) and a hard,
unblurred drop shadow. Edges stay one pixel per whole step of scale, so
they stay crisp at 1.5.

std.ui draws square corners and has no docking, so Claymore's corner
radius and its tab and panel styles are not here. Floating is the same
as Modern for that reason.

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
will: it runs `uiVs` and `uiFs` on the CPU, with the GPU's fill rules,
scissor rectangles and alpha blending. The tests compare its pixels, so
how a GUI looks is checked on every platform without a GPU. How the GPU
path will draw the same data is in
[`docs/graphics.md`](../docs/graphics.md#std-ui-the-first-slice).

## Testing a GUI

Because input can come from calls as well as events, a test can drive the
interface frame by frame, as the program above does: `mouseMove`,
`mouseDown`, `mouseUp`, `wheel`, `key`, `keyDown`/`keyUp` for held keys
such as shift, and `typeText`. `itemRect()` says where the last widget
went, `hotId()`, `activeId()` and `focusId()` which widget is under the
mouse, held down or being edited (compare with `gui.id(label)`), and
`DrawData.checksum()` and `ui.imageChecksum(img)` pin what was drawn.

## Not there yet

- Drawing on the GPU: it needs buffers, pipelines and scissor
  rectangles from renderer slice 2 (#16).
- Text input events outside Wayland, IME composition (preedit), the
  clipboard, mouse cursor shapes.
- Kerning, images and custom drawing inside the GUI, keyboard navigation
  beyond Tab, menus, popups and tooltips, docking.
- An accessibility tree for screen readers.

The [standard library reference](../docs/stdlib.md#ui) lists the whole
API.
