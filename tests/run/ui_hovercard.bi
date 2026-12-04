// The card a code area shows where the mouse rests: the marks' messages
// (each once), then the program's hover text as Markdown (code blocks,
// inline code, strong text, links, rules, lists) with the markup gone,
// under the hovered line rather than over it.
import std.ui;
import std.window;

fn frame(ui.Ui gui, ref str code, view ui.CodeOptions opts, ref ui.AreaInfo info) : window.AccessTree {
    gui.beginFrame(640, 400);
    if gui.beginWindow("Edit", ui.Rect.new(0.0, 0.0, 640.0, 400.0)) {
        gui.codeArea("Code", ref code, 300.0, opts);
        info = gui.areaInfo(gui.id("Code")) ?? ui.AreaInfo {};
        gui.endWindow();
    }
    gui.endFrame();
    gui.accessTree()
}

fn main() {
    let gui = ui.new();
    var code = "fn main() \{\n    let speed = 2.0;\n    move(speed);\n\}\n";
    var opts = ui.CodeOptions {};
    let at = code.find("move") ?? 0;
    let msg = "error: no function `mvoe`, did you mean `move`?";
    ref opts.marks.push(ui.TextMark { from: at, to: at + 4, color: ui.hex(0xE06C75, 1.0), message: msg });
    ref opts.marks.push(ui.TextMark { from: at, to: at + 4, color: ui.hex(0xE06C75, 1.0), message: msg });
    opts.hoverInfo = "```bismuth\nfn move(f32 by)\n```\n\nfunction of `game`\n\n---\n\nMoves the player **forward**\nby `by`.\n\n- See [the guide](https://example.com/guide)\n- Fires `onMoved`";
    var info = ui.AreaInfo {};
    frame(gui, ref code, opts, ref info);
    let lh = f32(gui.lineHeight());
    gui.mouseMove(info.rect.x + gui.measure("    mo"), info.rect.y + lh * 2.5);
    var tree = frame(gui, ref code, opts, ref info);
    for i in 0..20 { tree = frame(gui, ref code, opts, ref info); }
    print("hovering byte {info.hover} (move is {at}..{at + 4}), resting {info.hoverStill}");
    var found = false;
    for n in tree.nodes {
        if n.role != window.AccessRole.Tooltip { continue; }
        found = true;
        let lineBottom = info.rect.y + 3.0 * lh;
        print("card under the hovered line {n.y >= lineBottom - 0.5}, not over it {n.y + n.height <= info.rect.y + 2.0 * lh || n.y >= lineBottom - 0.5}");
        for c in n.children {
            for m in tree.nodes {
                if m.id == c { print("{m.role}:\n{m.name}"); }
            }
        }
    }
    print("card shown {found}");

    // the same card from a program's own editor: beginTooltipAt and hoverCard
    let anchor = ui.Rect.new(100.0, 40.0, 30.0, lh);
    var t2 = tree;
    for i in 0..3 {
        gui.beginFrame(640, 400);
        gui.beginTooltipAt(anchor);
        gui.hoverCard([ui.HoverNote { message: "warning: `x` is never read", color: ui.hex(0xE5C07B, 1.0) }], "```\nlet x = 1;\n```\n\nlocal binding");
        gui.endTooltip();
        gui.endFrame();
        t2 = gui.accessTree();
    }
    for n in t2.nodes {
        if n.role != window.AccessRole.Tooltip { continue; }
        print("own card under its anchor {n.y >= anchor.y + anchor.h - 0.5}, from its left {n.x <= anchor.x + 0.5}");
        for c in n.children {
            for m in t2.nodes {
                if m.id == c { print("{m.role}:\n{m.name}"); }
            }
        }
    }
}
