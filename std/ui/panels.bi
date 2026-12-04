// Windows placed by the program, panels, tab bars and splitters: what an
// editor docks its panels with. A window remembers where the user put it,
// unless setNextWindowPos / setNextWindowSize say otherwise (every frame,
// once, or when it appears); WindowOptions leave out its title bar,
// resize grip, collapsing, dragging or raising; a panel is a window with
// none of them, at a rectangle given every frame. split divides a
// rectangle in two at a handle the user drags, and a tab bar shows one of
// its tabs at a time:
//
//     let (left, right) = gui.split("main", screen, ref leftW, true);
//     if gui.beginPanel("Scene", left) { ...; gui.endWindow(); }
//     if gui.beginPanel("Inspector", right) {
//         gui.beginTabBar("tabs");
//         if gui.tabItem("Object") { ... }
//         if gui.tabItem("World") { ... }
//         gui.endTabBar();
//         gui.endWindow();
//     }

// WindowOptions is what a window has. The defaults are a normal window.
struct WindowOptions {
    bool titleBar = true;       // a title bar (without it, nothing to drag or collapse)
    bool resize = true;         // a grip at the bottom right
    bool move = true;           // dragged by its title bar
    bool collapse = true;       // the title bar's arrow folds it
    bool bringToFront = true;   // a click on it raises it above the others
    bool menuBar = false;       // a menu bar under the title (beginMenuBar fills it)

    // panel is a window with none of them: placed and sized by the
    // program, drawn in the order it was first begun.
    fn panel() : WindowOptions {
        WindowOptions { titleBar: false, resize: false, move: false, collapse: false, bringToFront: false }
    }
}

// Cond is when setNextWindowPos and setNextWindowSize apply.
enum Cond {
    Always,         // every frame they are called
    Once,           // the first time the window is begun
    Appearing,      // when the window shows after a frame it didn't (and the first time)
}

// Placement is a setNextWindow call waiting for the next beginWindow.
struct Placement {
    bool set = false;
    vec2 v = vec2(0.0, 0.0);
    Cond cond = Cond.Always;

    fn applies(view self, bool fresh, bool appearing) : bool {
        if !self.set { return false; }
        match self.cond {
            Always => true,
            Once => fresh,
            Appearing => appearing,
        }
    }
}

// TabBar is a tab bar being laid out: its row, where the next tab goes,
// the selected tab (0: the first) and the first tab seen.
struct TabBar {
    u32 id;
    Rect row;
    f32 x;
    u32 selected;
    u32 first = 0;
    bool selectedSeen = false;
}

impl State {
    fn setNextWindowPos(ref self, f32 x, f32 y, Cond c) { self.nextPos = Placement { set: true, v: vec2(x, y), cond: c }; }

    fn setNextWindowSize(ref self, f32 w, f32 h, Cond c) { self.nextSize = Placement { set: true, v: vec2(w, h), cond: c }; }

    // setWindowRect moves and sizes a window that has shown, now.
    fn setWindowRect(ref self, view str title, Rect r) {
        let i = self.findWindow(hashStr(FNV_OFFSET, title));
        if i >= 0 { self.windows[i].rect = r; }
    }

    // beginPanel begins a window at r this frame, without chrome, that a
    // click doesn't raise.
    fn beginPanel(ref self, view str label, Rect r) : bool {
        ref self.setNextWindowPos(r.x, r.y, Cond.Always);
        ref self.setNextWindowSize(r.w, r.h, Cond.Always);
        ref self.beginWindow(label, r, WindowOptions.panel())
    }

    // ---------------------------------------------------------------- tab bars

    fn beginTabBar(ref self, view str label) {
        let id = self.id(label);
        let row = ref self.place(0.0, self.frameH());
        ref self.tabBars.push(TabBar { id: id, row: row, x: row.x, selected: self.tabsShown.get(id) ?? 0 });
        ref self.ids.push(id);
        let an = ref self.accessItem(id, window.AccessRole.TabList, shown(label), row);
        ref self.accessOpen(an);
    }

    // tabItem is one tab of the bar; it reports whether it is the one
    // shown (a click selects it; at first, the first tab is). select picks
    // it as a click does (ImGuiTabItemFlags_SetSelected).
    fn tabItem(ref self, view str label, bool select = false) : bool {
        let k = self.tabBars.len() - 1;
        if k < 0 { panic("ui: tabItem outside beginTabBar"); }
        let id = self.id(label);
        let t = self.theme;
        let text = shown(label);
        let tw = ref self.textW(text);
        var bar = self.tabBars[k];
        let r = Rect.new(bar.x, bar.row.y, tw + 2.0 * t.padX, bar.row.h);
        bar.x = r.right() + 2.0;
        if bar.first == 0 { bar.first = id; }
        self.lastItem = r;
        let i = ref self.behave(id, r);
        // a click shows the tab from the next frame, so one tab shows per frame
        if i.clicked || select { ref self.tabsShown.set(bar.id, id); }
        let on = bar.selected == id || (bar.selected == 0 && bar.first == id);
        if on { bar.selectedSeen = true; }
        let an = ref self.accessItem(id, window.AccessRole.Tab, text, r);
        if an >= 0 {
            self.anodes[an].selected = on;
            self.anodes[an].actions = [window.AccessAction.Press];
        }
        self.tabBars[k] = bar;
        if self.visible(r) {
            let bg = on ? t.tabActive : (i.hovered ? t.tabHover : t.tab);
            ref self.fillRect(r, bg, t.frameRounding, Corners.top());
            ref self.drawTextIn(r, r.x + t.padX, r.y + t.padY, text, t.text);
        }
        on
    }

    fn endTabBar(ref self) {
        let k = self.tabBars.len() - 1;
        if k < 0 { panic("ui: endTabBar without beginTabBar"); }
        let bar = self.tabBars[k];
        ref self.tabBars.pop();
        ref self.popId();
        ref self.accessClose();
        // the selected tab went away: the first one shows from now on
        if !bar.selectedSeen && (self.tabsShown.get(bar.id) ?? 0) == bar.selected { ref self.tabsShown.set(bar.id, bar.first); }
        ref self.drawRect(Rect.new(bar.row.x, bar.row.bottom() - 1.0, bar.row.w, 1.0), self.theme.tabActive);
    }

    // ---------------------------------------------------------------- splitters

    // split divides area at `at` pixels from its left (or top, when not
    // vertical) edge with a handle the user drags, keeping each side at
    // least `least` pixels, and returns the two sides.
    fn split(ref self, view str label, Rect area, ref f32 at, bool vertical, f32 least) : (Rect, Rect) {
        let id = self.id(label);
        let t = self.theme;
        let thick = t.splitter;
        let size = vertical ? area.w : area.h;
        let lo = min(least, (size - thick) * 0.5);
        at = at.clampTo(lo, max(size - thick - lo, lo)).floor();
        let handle = vertical ? Rect.new(area.x + at, area.y, thick, area.h) : Rect.new(area.x, area.y + at, area.w, thick);
        let i = ref self.behave(id, handle);
        if i.pressed { self.dragOffset = self.mouse - vec2(handle.x, handle.y); }
        if i.held {
            let p = vertical ? self.mouse.x - self.dragOffset.x - area.x : self.mouse.y - self.dragOffset.y - area.y;
            at = p.clampTo(lo, max(size - thick - lo, lo)).floor();
        }
        if i.hovered || i.held { self.cursorWant = vertical ? window.Cursor.ResizeEW : window.Cursor.ResizeNS; }
        let shownAt = vertical ? Rect.new(area.x + at, area.y, thick, area.h) : Rect.new(area.x, area.y + at, area.w, thick);
        ref self.fillRect(shownAt, i.held ? t.resizeGripActive : (i.hovered ? t.buttonHover : t.separator));
        if vertical {
            return (Rect.new(area.x, area.y, at, area.h), Rect.new(area.x + at + thick, area.y, area.w - at - thick, area.h));
        }
        (Rect.new(area.x, area.y, area.w, at), Rect.new(area.x, area.y + at + thick, area.w, area.h - at - thick))
    }
}
