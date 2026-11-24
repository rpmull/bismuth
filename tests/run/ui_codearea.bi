// std.ui code areas: a text area for source code. Line and column helpers;
// a highlighter asked again only when the text changes; the area's own
// undo (typing in one step, a step per frame apart, redo); commands from
// the program (focus, select, copy, go to, paste, undo, replace); keys
// left to the program and a completion popup opened at the caret picking
// with Down and Enter; a squiggle under a mark and the character the
// resting mouse is on; a right click; the program changing the text while
// it is edited (the caret kept in place); the caret kept while unfocused;
// read-only.
import std.ui;
import std.window;

// keywordSpans colours each "fn" in s.
fn keywordSpans(view str s) : List<ui.TextSpan> {
    var out = List<ui.TextSpan>();
    var i = 0;
    while i + 1 < s.len() {
        if s.byteAt(i) == 102 && s.byteAt(i + 1) == 110 {
            ref out.push(ui.TextSpan { from: i, to: i + 2, color: ui.hex(0xC678DD, 1.0) });
            i += 2;
        } else {
            i += 1;
        }
    }
    out
}

struct Run {
    int calls = 0;
    str picked = "";
    bool popup = false;
}

fn frame(ui.Ui gui, ref str code, view ui.CodeOptions opts, ref Run run) : bool {
    gui.beginFrame(400, 300);
    var calls = run.calls;
    let changed = gui.codeAreaWith("Code", ref code, 120.0, opts, s => {
        calls += 1;
        keywordSpans(s)
    });
    run.calls = calls;
    if run.popup {
        let info = gui.areaInfo(gui.id("Code"));
        if info != null { gui.openPopupAt("##complete", info.caretRect); }
        if gui.beginPopup("##complete") {
            if gui.selectable("alpha") { run.picked = "alpha"; }
            if gui.selectable("beta") { run.picked = "beta"; }
            gui.endPopup();
        }
        if run.picked != "" { run.popup = false; }
    }
    gui.endFrame();
    changed
}

fn info(ui.Ui gui) : ui.AreaInfo { gui.areaInfo(gui.id("Code")) ?? ui.AreaInfo {} }

fn ctrl(ui.Ui gui, window.Key k) {
    gui.keyDown(window.Key.LeftControl);
    gui.key(k);
    gui.keyUp(window.Key.LeftControl);
}

fn main() {
    // lines and columns, in bytes
    let t = "ab\ncd\n\nef";
    let (l, c) = ui.lineColumn(t, 4);
    print("lineColumn: {l}:{c}, lineOffset: {ui.lineOffset(t, 1, 1)} {ui.lineOffset(t, 2, 5)} {ui.lineOffset(t, 3, 1)} {ui.lineOffset(t, 9, 0)}");

    let gui = ui.new();
    var code = "";
    var run = Run {};
    let opts = ui.CodeOptions {};
    frame(gui, ref code, opts, ref run);
    let id = gui.id("Code");
    print("laid out: focused {info(gui).focused}, highlighted {run.calls} time(s)");

    // focus from the program, then typing
    gui.areaCommand(id, ui.AreaCommand.Focus);
    frame(gui, ref code, opts, ref run);
    print("focus command: focused {info(gui).focused}, highlighted {run.calls} time(s)");
    gui.typeText("fn main() \{\}");
    frame(gui, ref code, opts, ref run);
    frame(gui, ref code, opts, ref run);
    print("typed: {code:?}, highlighted {run.calls} time(s), caret {info(gui).caret}, can undo {info(gui).canUndo}");

    // undo and redo from the keyboard
    ctrl(gui, window.Key.Z);
    frame(gui, ref code, opts, ref run);
    print("ctrl+Z: {code:?}, can redo {info(gui).canRedo}");
    ctrl(gui, window.Key.Y);
    frame(gui, ref code, opts, ref run);
    print("ctrl+Y: {code:?}, caret {info(gui).caret}");
    // typing in two frames is one step, apart from the redone one
    gui.typeText("x");
    frame(gui, ref code, opts, ref run);
    gui.typeText("y");
    frame(gui, ref code, opts, ref run);
    ctrl(gui, window.Key.Z);
    frame(gui, ref code, opts, ref run);
    print("typed xy then ctrl+Z: {code:?}");

    // commands: select and copy, go to and paste, undo, replace
    gui.areaCommand(id, ui.AreaCommand.Select(3, 7));
    gui.areaCommand(id, ui.AreaCommand.Copy);
    frame(gui, ref code, opts, ref run);
    print("select 3..7 and copy: {gui.clipboard():?}, selection {info(gui).anchor}..{info(gui).caret}");
    gui.areaCommand(id, ui.AreaCommand.GoTo(0, 100));
    gui.areaCommand(id, ui.AreaCommand.Paste);
    frame(gui, ref code, opts, ref run);
    print("go to the line's end and paste: {code:?}");
    gui.areaCommand(id, ui.AreaCommand.Undo);
    frame(gui, ref code, opts, ref run);
    print("undo command: {code:?}");
    gui.areaCommand(id, ui.AreaCommand.Replace(3, 7, "start"));
    frame(gui, ref code, opts, ref run);
    print("replace 3..7: {code:?}, caret {info(gui).caret}, line {info(gui).line}, column {info(gui).column}");
    gui.areaCommand(id, ui.AreaCommand.SelectAll);
    gui.areaCommand(id, ui.AreaCommand.Cut);
    frame(gui, ref code, opts, ref run);
    print("select all and cut: {code:?}, clipboard {gui.clipboard():?}");
    gui.areaCommand(id, ui.AreaCommand.Insert("fn main() \{\r\n\}"));
    frame(gui, ref code, opts, ref run);
    print("insert: {code:?}, line {info(gui).line}, lines {info(gui).lines}");

    // keys left to the program: Enter types nothing, Up moves nothing; a
    // completion list at the caret takes Down and Enter
    let pass = ui.CodeOptions { passKeys: [window.Key.Up, window.Key.Down, window.Key.Enter, window.Key.Escape] };
    run.popup = true;
    frame(gui, ref code, pass, ref run);
    frame(gui, ref code, pass, ref run);
    frame(gui, ref code, pass, ref run);
    let caretBefore = info(gui).caret;
    let cr = info(gui).caretRect;
    let pr = gui.windowRect("##complete") ?? ui.Rect.new(0.0, 0.0, 0.0, 0.0);
    print("completion list under the caret: {pr.y >= cr.bottom() - 1.0 && pr.x <= cr.x + 1.0 && pr.w > 0.0}");
    gui.key(window.Key.Up);
    gui.key(window.Key.Down);
    frame(gui, ref code, pass, ref run);
    gui.key(window.Key.Enter);
    frame(gui, ref code, pass, ref run);
    frame(gui, ref code, pass, ref run);
    frame(gui, ref code, pass, ref run);
    print("picked {run.picked:?}, text {code:?}, caret kept {info(gui).caret == caretBefore}, focused {info(gui).focused}");
    // ctrl+Space types no space
    ctrl(gui, window.Key.Space);
    gui.typeText(" ");
    frame(gui, ref code, pass, ref run);
    print("ctrl+Space: {code:?}");

    // a mark: its squiggle, and the character the resting mouse is on
    var marked = ui.CodeOptions {};
    ref marked.marks.push(ui.TextMark { from: 3, to: 7, color: ui.hex(0xE06C75, 1.0), message: "unknown name main" });
    marked.hoverInfo = "fn main()";
    let r = info(gui).rect;
    gui.mouseMove(r.x + gui.measure("fn ma") - 1.0, r.y + f32(gui.lineHeight()) * 0.5);
    for i in 0..20 { frame(gui, ref code, marked, ref run); }
    let hv = info(gui);
    print("hover: byte {hv.hover}, mark {hv.hoverMark}, resting {hv.hoverStill}");
    // a right click there: the caret goes to it, and the menu may open
    gui.mouseDown(window.MouseButton.Right);
    frame(gui, ref code, marked, ref run);
    gui.mouseUp(window.MouseButton.Right);
    frame(gui, ref code, marked, ref run);
    let rc = info(gui);
    print("right click: menu {rc.contextClicked}, caret on line {rc.line} near byte 4 {rc.caret >= 4 && rc.caret <= 5}");

    // the program changes the text while it is edited
    gui.areaCommand(id, ui.AreaCommand.GoTo(0, 3));
    frame(gui, ref code, opts, ref run);
    code = "// x\n{code}";
    frame(gui, ref code, opts, ref run);
    print("text changed by the program: caret {info(gui).caret} (line {info(gui).line}, column {info(gui).column})");
    ctrl(gui, window.Key.Z);
    frame(gui, ref code, opts, ref run);
    print("ctrl+Z takes it back: {code:?}");

    // unfocused, the caret is kept; Focus brings it back
    gui.key(window.Key.Escape);
    frame(gui, ref code, opts, ref run);
    print("Escape: focused {info(gui).focused}, caret kept {info(gui).caret}");
    gui.areaCommand(id, ui.AreaCommand.Focus);
    frame(gui, ref code, opts, ref run);
    print("focus again: focused {info(gui).focused}, caret {info(gui).caret}");

    // read-only: selecting and copying only
    let ro = ui.CodeOptions { readOnly: true };
    gui.typeText("zzz");
    gui.key(window.Key.Backspace);
    frame(gui, ref code, ro, ref run);
    gui.keyDown(window.Key.LeftControl);
    gui.key(window.Key.A);
    gui.key(window.Key.X);
    gui.keyUp(window.Key.LeftControl);
    frame(gui, ref code, ro, ref run);
    print("read-only: {code:?}, ctrl+X copied {gui.clipboard() == code}");
}
