// Popups, modal popups, tooltips and menus, as Dear ImGui has them.
//
// A popup is opened by id (openPopup) and shows while beginPopup with the
// same id is called each frame, laid out like a window: it sizes itself
// to what it holds (the first frame it shows it is laid out unseen, to
// measure it), opens where the mouse was, and stays inside the display.
// Popups stack: one opened while another is being laid out opens above
// it, and closing one closes those above. A click outside closes the
// popups above the window clicked (a modal stays), Escape closes the top
// one (not a modal), and closeCurrentPopup closes the one being laid out
// (with the menus it is in: an item picked in a submenu closes them all).
//
// A modal popup has a title bar, opens in the middle of the display, dims
// everything under it and takes the mouse from it. A tooltip follows the
// mouse and takes no input. Menus are popups opened from a menu bar (a
// window's, or the main one across the top of the display) or from an
// item of another menu, which opens its submenu when hovered; the arrow
// keys move through a menu's items, Right opens a submenu, Left closes
// it, Enter picks the item.
//
//     if gui.beginMenuBar() {
//         if gui.beginMenu("File") {
//             if gui.menuItem("Save", "Ctrl+S") { save(); }
//             if gui.beginMenu("Recent") { ...; gui.endMenu(); }
//             gui.endMenu();
//         }
//         gui.endMenuBar();
//     }
//     gui.button("Delete");
//     if gui.beginPopupContextItem() {             // right-click on the button
//         if gui.menuItem("Really delete") { remove(); }
//         gui.endPopup();
//     }

// PopupKind is what a popup is: it decides where it goes and what closes it.
enum PopupKind {
    Popup,      // at the mouse, closed by a click outside or Escape
    Modal,      // centred, titled, dims and blocks what is under it; closed only by the program
    Menu,       // beside the menu item, or under the menu bar's item, that opened it
    Combo,      // under the field that opened it (above when there is no room)
    Tooltip,    // beside the mouse, taking no input
}

// PopupRef is an open popup, kept between frames.
struct PopupRef {
    u32 id;
    PopupKind kind = PopupKind.Popup;
    vec2 pos = vec2(0.0, 0.0);                          // the mouse when it opened
    Rect anchor = Rect { x: 0.0, y: 0.0, w: 0.0, h: 0.0 };  // the item it opens beside or under
    bool below = false;                                 // a menu bar's menu: under its item
    u32 opener = 0;                                     // the menu bar that opened it
    int openFrame = 0;
    u32 navId = 0;                                      // the item the keyboard is on
    bool navShown = false;                              // the keyboard moved: highlight navId
    bool navFirst = false;                              // opened by the keyboard: start on the first item
    f32 labelW = 0.0;                                   // a menu's widest label and shortcut, last frame
    f32 shortcutW = 0.0;
    f32 minW = 0.0;                                     // a combo's: as wide as its field
    f32 maxH = 0.0;                                     // 0: as tall as the display allows
    bool atAnchor = false;                              // openPopupAt's: under anchor (above when there is no room)
}

// SavedItem is the last item, kept across a tooltip laid out after it.
struct SavedItem {
    Rect rect;
    u32 id;
    bool hovered;
}

// PopupFrame is a popup (or tooltip) being laid out this frame.
struct PopupFrame {
    int level;              // its index in popups; a tooltip's is the popup it is in's
    u32 id;
    int wi;                 // its window
    bool tooltip = false;
    bool hidden = false;
    f32 pad = 0.0;
    List<u32> nav = List<u32>();         // the items the arrow keys move through, in order
    List<bool> navMenu = List<bool>();   // which of them open a submenu
    f32 labelW = 0.0;
    f32 shortcutW = 0.0;
    // the item that opened it (a menu's header, a combo's field), the last
    // item again once it ends, as Dear ImGui's ParentLastItemDataBackup
    Rect parentRect = Rect { x: 0.0, y: 0.0, w: 0.0, h: 0.0 };
    u32 parentId = 0;
    bool parentHovered = false;
}

impl State {
    // ---------------------------------------------------------------- the stack

    // popupLevel is where a popup opened now goes in the stack: above the
    // popup being laid out, or at the bottom.
    fn popupLevel(view self) : int {
        let n = self.popupBegun.len();
        n == 0 ? 0 : self.popupBegun[n - 1].level + 1
    }

    // curPopup is the index in popups of the popup being laid out, or -1.
    fn curPopup(view self) : int {
        var k = self.popupBegun.len() - 1;
        while k >= 0 {
            if !self.popupBegun[k].tooltip {
                // one closed earlier this frame (a picked item) is laid out
                // to its end but no longer takes the keyboard or anchors
                let level = self.popupBegun[k].level;
                if level >= self.popups.len() || self.popups[level].id != self.popupBegun[k].id { return -1; }
                return level;
            }
            k -= 1;
        }
        -1
    }

    fn closePopupsTo(ref self, int n) {
        while self.popups.len() > max(n, 0) { ref self.popups.pop(); }
    }

    fn isPopupOpen(view self, u32 id) : bool {
        let level = self.popupLevel();
        self.popups.len() > level && self.popups[level].id == id
    }

    // openPopupRef opens p at the current level, closing what was open
    // there and above. Opened again while it is open (as when called every
    // frame) it stays where it is.
    fn openPopupRef(ref self, PopupRef p) {
        let level = self.popupLevel();
        if self.popups.len() > level && self.popups[level].id == p.id && self.popups[level].openFrame >= self.frame - 1 {
            self.popups[level].openFrame = self.frame;
            // one opened at a place follows it (a caret that moved)
            if p.atAnchor { self.popups[level].anchor = p.anchor; }
            return;
        }
        ref self.closePopupsTo(level);
        var q = p;
        q.openFrame = self.frame;
        q.pos = self.mouse;
        ref self.popups.push(q);
    }

    fn openPopup(ref self, view str strId) { ref self.openPopupRef(PopupRef { id: self.id(strId) }); }

    // openPopupAt opens popup strId under anchor (above it when there is
    // no room below) rather than at the mouse: a completion list under a
    // text area's caret (AreaInfo.caretRect). keyboard starts the arrow
    // keys on its first item, so Enter picks it.
    fn openPopupAt(ref self, view str strId, Rect anchor, bool keyboard = true) {
        ref self.openPopupRef(PopupRef { id: self.id(strId), anchor: anchor, atAnchor: true, navFirst: keyboard });
    }

    // closeCurrentPopup closes the popup being laid out (and those above
    // it). In a menu it closes the menus it is in too, down to the popup
    // or menu bar that opened the first.
    fn closeCurrentPopup(ref self) {
        var k = self.curPopup();
        if k < 0 { return; }
        while k > 0 && self.popups[k].kind == PopupKind.Menu && self.popups[k - 1].kind != PopupKind.Modal { k -= 1; }
        ref self.closePopupsTo(k);
    }

    // popupsNewFrame, at the start of a frame (the window under the mouse
    // known): a click closes the popups above the window it is on, never a
    // modal; and a modal popup takes the mouse from what is under it.
    fn popupsNewFrame(ref self) {
        self.clickClosed = 0;
        if self.popups.len() == 0 { return; }
        var top = -1;               // the top modal shown last frame
        for k in 0..self.popups.len() {
            if self.popups[k].kind == PopupKind.Modal {
                let wi = self.findWindow(self.popups[k].id);
                if wi >= 0 && self.windows[wi].lastFrame == self.frame - 1 { top = k; }
            }
        }
        if self.pressed[0] || self.pressed[1] {
            var keep = top + 1;
            for k in 0..self.popups.len() {
                if self.popups[k].id == self.hoveredWin && k + 1 > keep { keep = k + 1; }
            }
            if keep < self.popups.len() {
                self.clickClosed = self.popups[max(keep, 0)].id;
                ref self.closePopupsTo(keep);
            }
        }
        if top >= 0 {
            var over = false;
            for k in top..self.popups.len() {
                if self.popups[k].id == self.hoveredWin { over = true; }
            }
            if !over { self.hoveredWin = self.popups[top].id; }
        }
    }

    // popupsEndFrame: Escape (not taken by a text field) closes the top
    // popup unless it is modal, and popups not laid out this frame close.
    fn popupsEndFrame(ref self) {
        let n = self.popups.len();
        if n > 0 && self.popups[n - 1].kind != PopupKind.Modal && ref self.takeKey(window.Key.Escape) {
            ref self.closePopupsTo(n - 1);
        }
        var k = 0;
        while k < self.popups.len() {
            let wi = self.findWindow(self.popups[k].id);
            let shown = wi >= 0 && self.windows[wi].lastFrame == self.frame;
            if !shown && self.popups[k].openFrame < self.frame {
                ref self.closePopupsTo(k);
                break;
            }
            k += 1;
        }
    }

    // takeKey removes the first press of k waiting this frame, and reports
    // whether there was one.
    fn takeKey(ref self, window.Key k) : bool {
        for i in 0..self.events.len() {
            match self.events[i] {
                Key(key, s, c, m) => if key == k {
                    ref self.events.remove(i);
                    return true;
                },
                Text(t) => {},
            }
        }
        false
    }

    // ---------------------------------------------------------------- popup windows

    // popupPos is where a w x h popup goes: beside or under the item it
    // opens from, or at the mouse, turned to the other side when it would
    // leave the display, and kept inside it.
    fn popupPos(view self, view PopupRef p, f32 w, f32 h) : vec2 {
        let sw = f32(self.width);
        let sh = f32(self.height);
        let a = p.anchor;
        var x = p.pos.x;
        var y = p.pos.y;
        if p.kind == PopupKind.Combo || (p.kind == PopupKind.Menu && p.below) || p.atAnchor {
            x = a.x;
            y = a.bottom();
            if y + h > sh && a.y - h >= 0.0 { y = a.y - h; }
        } else if p.kind == PopupKind.Menu {
            x = a.right();
            y = a.y;
            if x + w > sw && a.x - w >= 0.0 { x = a.x - w; }
        } else if p.kind == PopupKind.Tooltip {
            let s = self.scale;
            x = p.pos.x + 16.0 * s;
            y = p.pos.y + 10.0 * s;
            if x + w > sw { x = p.pos.x - 8.0 * s - w; }
            if y + h > sh { y = p.pos.y - 4.0 * s - h; }
        } else {
            if x + w > sw && p.pos.x - w >= 0.0 { x = p.pos.x - w; }
            if y + h > sh && p.pos.y - h >= 0.0 { y = p.pos.y - h; }
        }
        x = x.clampTo(0.0, max(sw - w, 0.0));
        y = y.clampTo(0.0, max(sh - h, 0.0));
        vec2(x.floor(), y.floor())
    }

    // beginFloat begins a popup's (or tooltip's) window: above every other
    // window, sized to what it held last frame, with a background and an
    // outline (a modal adds a title bar and dims the display). The first
    // frame it shows it is laid out but not drawn, to measure it.
    fn beginFloat(ref self, int level, view PopupRef p, view str title, window.AccessRole role, bool closable = false) {
        let t = self.theme;
        let id = p.id;
        var wi = self.findWindow(id);
        let fresh = wi < 0;
        if fresh {
            ref self.windows.push(Win {
                id: id, title: shown(title), rect: Rect.new(p.pos.x, p.pos.y, 0.0, 0.0), collapsed: false, scroll: 0.0,
                contentH: 0.0, lastFrame: 0, list: DrawList.new(), overlay: true,
            });
            wi = self.windows.len() - 1;
            ref self.order.push(wi);
        }
        if self.windows[wi].lastFrame == self.frame { panic("ui: popup \"{title}\" begun twice in a frame"); }
        let wasHidden = self.windows[wi].hidden;
        let hidden = fresh || self.windows[wi].lastFrame != self.frame - 1;
        let tooltip = p.kind == PopupKind.Tooltip;
        let modal = p.kind == PopupKind.Modal;
        let pad = t.windowPad;
        let th = modal ? self.titleH() : 0.0;
        let screen = Rect.new(0.0, 0.0, f32(self.width), f32(self.height));
        var w = max(self.windows[wi].contentW + 2.0 * pad, p.minW);
        if modal { w = max(w, (ref self.textW(shown(title))) + 2.0 * t.padX + (closable ? self.lineH() + t.padX : 0.0)); }
        var h = self.windows[wi].contentH + th;
        if p.maxH > 0.0 { h = min(h, p.maxH); }
        h = min(h, screen.h);
        w = min(w, screen.w);
        var at = vec2(0.0, 0.0);
        if modal && !(hidden || wasHidden) {
            at = vec2(self.windows[wi].rect.x, self.windows[wi].rect.y);
        } else if modal {
            at = vec2(((screen.w - w) * 0.5).floor(), ((screen.h - h) * 0.5).floor());
        } else {
            at = self.popupPos(p, w, h);
        }
        var rect = Rect.new(at.x, at.y, w, h);
        self.windows[wi].lastFrame = self.frame;
        self.windows[wi].input = !tooltip;
        self.windows[wi].hidden = hidden;
        self.windows[wi].modal = modal;
        ref self.bringToFront(wi);
        ref self.windows[wi].list.reset(screen);
        ref self.ids.push(id);
        // a region for the chrome, so that it draws into this window
        ref self.regions.push(Region { id: id, layer: wi, clip: screen, left: 0.0, right: 0.0, top: 0.0, cursorY: 0.0 });
        if modal {
            ref self.fillRect(screen, t.modalDim);
            // dragged by its title bar
            let bar = Rect.new(rect.x, rect.y, rect.w, th);
            let ti = ref self.behave(self.id("#title"), bar);
            if ti.pressed { self.dragOffset = self.mouse - vec2(rect.x, rect.y); }
            if ti.held {
                rect.x = (self.mouse.x - self.dragOffset.x).floor();
                rect.y = (self.mouse.y - self.dragOffset.y).floor();
            }
        }
        self.windows[wi].rect = rect;
        ref self.fillRect(rect, t.popupBg, t.popupRounding);
        if modal {
            let bar = Rect.new(rect.x, rect.y, rect.w, th);
            ref self.fillRect(bar, t.titleBgActive, t.popupRounding, Corners.top());
            ref self.drawTextIn(bar, rect.x + t.padX, rect.y + t.padY, shown(title), t.titleText);
            if closable {
                let s = self.lineH();
                let cb = Rect.new(bar.right() - t.padX - s, bar.y + t.padY, s, s);
                let ci = ref self.behave(self.id("#close"), cb);
                if ci.hovered { ref self.fillCircle(vec2(cb.x + s * 0.5, cb.y + s * 0.5), s * 0.5, ci.held ? t.buttonActive : t.buttonHover); }
                let k = (s * 0.25).floor();
                let c = vec2(cb.x + s * 0.5, cb.y + s * 0.5);
                ref self.stroke([vec2(c.x - k, c.y - k), vec2(c.x + k, c.y + k)], t.titleText, 1.0, false);
                ref self.stroke([vec2(c.x + k, c.y - k), vec2(c.x - k, c.y + k)], t.titleText, 1.0, false);
                if ci.clicked { ref self.closePopupsTo(level); }
            }
        }
        ref self.strokeRect(rect, t.popupBorder, t.popupRounding, t.border);
        ref self.regions.pop();
        // the content, scrolled when it is taller than the popup
        let area = Rect.new(rect.x, rect.y + th, rect.w, rect.h - th);
        let contentH = self.windows[wi].contentH;
        let bar = contentH > area.h + 0.5 ? t.scrollbar : 0.0;
        let clip = Rect.new(area.x + t.border, area.y + t.border, area.w - 2.0 * t.border - bar, area.h - 2.0 * t.border);
        ref self.windows[wi].list.pushClip(clip);
        let top = area.y + pad - self.windows[wi].scroll;
        // laid out unseen, the content is as wide as it wants; items that
        // fill the line take a default width
        let right = hidden ? area.x + pad + max(p.minW - 2.0 * pad, (t.fontSize * 12.0).floor()) : area.right() - pad - bar;
        ref self.regions.push(Region {
            id: id, layer: wi, clip: clip, left: area.x + pad, right: right, top: top, cursorY: top, maxY: top, maxX: area.x + pad,
            padBottom: pad,
        });
        // the popup's node (the item that opened it, a menu's or combo's, has the popup's id)
        let an = ref self.accessItem(hashStr(id, "#popup"), role, shown(title), rect);
        ref self.accessOpen(an);
        ref self.popupBegun.push(PopupFrame { level: level, id: id, wi: wi, tooltip: tooltip, hidden: hidden, pad: pad, parentRect: self.lastItem, parentId: self.lastId, parentHovered: self.lastHovered });
    }

    fn endFloat(ref self) {
        let n = self.popupBegun.len() - 1;
        if n < 0 { panic("ui: endPopup, endMenu, endCombo or endTooltip without its begin"); }
        let f = self.popupBegun[n];
        let reg = self.region();
        if reg.layer != f.wi || reg.id != f.id || reg.cols > 0 {
            panic("ui: endPopup, endMenu, endCombo or endTooltip inside a region, columns or table not ended");
        }
        ref self.regions.pop();
        let wi = f.wi;
        let t = self.theme;
        ref self.windows[wi].list.popClip();
        let modal = self.windows[wi].modal;
        let rect = self.windows[wi].rect;
        let th = modal ? self.titleH() : 0.0;
        let contentW = max(reg.maxX - reg.left, 0.0);
        let contentH = reg.maxY - reg.top + 2.0 * f.pad;
        self.windows[wi].contentW = contentW;
        self.windows[wi].contentH = contentH;
        let area = Rect.new(rect.x, rect.y + th, rect.w, rect.h - th);
        ref self.regions.push(Region { id: f.id, layer: wi, clip: rect, left: 0.0, right: 0.0, top: 0.0, cursorY: 0.0 });
        let sc = ref self.scrollbar(self.id("#scroll"), area, contentH, self.windows[wi].scroll, self.hoveredWin == f.id, 0.0);
        self.windows[wi].scroll = sc;
        ref self.regions.pop();
        if f.hidden { ref self.windows[wi].list.reset(Rect.new(0.0, 0.0, f32(self.width), f32(self.height))); }
        ref self.popupBegun.pop();
        ref self.ids.pop();
        ref self.accessClose();
        self.lastItem = f.parentRect;
        self.lastId = f.parentId;
        self.lastHovered = f.parentHovered;
        if f.tooltip || f.level >= self.popups.len() || self.popups[f.level].id != f.id { return; }
        // a menu's columns, for the next frame; the keyboard in the top popup
        self.popups[f.level].labelW = f.labelW;
        self.popups[f.level].shortcutW = f.shortcutW;
        if self.popups[f.level].navFirst && f.nav.len() > 0 {
            self.popups[f.level].navFirst = false;
            self.popups[f.level].navId = f.nav[0];
            self.popups[f.level].navShown = true;
        }
        if f.level == self.popups.len() - 1 { ref self.popupKeys(f); }
    }

    // popupKeys moves the top popup's keyboard highlight: Up and Down
    // through its items (round from the last to the first), Enter or Space
    // picks one, Right opens a submenu, Left closes this one if it is one.
    fn popupKeys(ref self, view PopupFrame f) {
        let k = f.level;
        var p = self.popups[k];
        let n = f.nav.len();
        if n > 0 {
            let at = f.nav.indexOf(p.navId);
            if ref self.takeKey(window.Key.Down) {
                p.navId = f.nav[at == null ? 0 : (at + 1) % n];
                p.navShown = true;
            }
            if ref self.takeKey(window.Key.Up) {
                p.navId = f.nav[at == null ? n - 1 : (at + n - 1) % n];
                p.navShown = true;
            }
            if ref self.takeKey(window.Key.Home) {
                p.navId = f.nav[0];
                p.navShown = true;
            }
            if ref self.takeKey(window.Key.End) {
                p.navId = f.nav[n - 1];
                p.navShown = true;
            }
        }
        let on = p.navId != 0 && f.nav.contains(p.navId);
        let enter = ref self.takeKey(window.Key.Enter);
        let kpEnter = ref self.takeKey(window.Key.KpEnter);
        let space = ref self.takeKey(window.Key.Space);
        if on && (enter || kpEnter || space) { self.navPressNext = p.navId; }
        if on && ref self.takeKey(window.Key.Right) {
            let at = f.nav.indexOf(p.navId) ?? 0;
            if f.navMenu[at] { self.navPressNext = p.navId; }
        }
        self.popups[k] = p;
        if p.kind == PopupKind.Menu && !p.below && k > 0 && ref self.takeKey(window.Key.Left) {
            ref self.closePopupsTo(k);
        }
    }

    // navItem adds item id to the keyboard's order in the popup being laid
    // out, and reports whether the keyboard is on it.
    fn navItem(ref self, u32 id, bool menu, bool hovered) : bool {
        let k = self.curPopup();
        if k < 0 { return false; }
        let n = self.popupBegun.len() - 1;
        var b = n;
        while b >= 0 && self.popupBegun[b].tooltip { b -= 1; }
        ref self.popupBegun[b].nav.push(id);
        ref self.popupBegun[b].navMenu.push(menu);
        // the mouse moving over an item takes the highlight there
        if hovered && self.mouse != self.prevMouse {
            self.popups[k].navId = id;
            self.popups[k].navShown = false;
        }
        self.popups[k].navShown && self.popups[k].navId == id
    }

    // ---------------------------------------------------------------- popups

    fn beginPopupId(ref self, u32 id, PopupKind kind, view str title, bool closable = false) : bool {
        let level = self.popupLevel();
        if self.popups.len() <= level || self.popups[level].id != id { return false; }
        var p = self.popups[level];
        p.kind = kind;
        self.popups[level].kind = kind;
        let role = kind == PopupKind.Modal ? window.AccessRole.Dialog : (kind == PopupKind.Popup ? window.AccessRole.Menu : window.AccessRole.Group);
        ref self.beginFloat(level, p, title, role, closable);
        true
    }

    fn beginPopup(ref self, view str strId) : bool { ref self.beginPopupId(self.id(strId), PopupKind.Popup, strId) }

    fn beginPopupModal(ref self, view str name, bool closable) : bool { ref self.beginPopupId(self.id(name), PopupKind.Modal, name, closable) }

    fn endPopup(ref self) { ref self.endFloat(); }

    // beginPopupContextItem opens a popup when button is released over the
    // last item (with strId's id, or the item's own), and begins it.
    fn beginPopupContextItem(ref self, view str strId, int button) : bool {
        if button < 0 { return false; }
        let id = strId.isEmpty() ? self.lastId : self.id(strId);
        if id == 0 { panic("ui: beginPopupContextItem after an item without an id: give it one (\"##name\")"); }
        if self.released[button] && (self.active == 0 || self.active == self.lastId) && self.hoverable(self.lastItem) {
            ref self.openPopupRef(PopupRef { id: id });
        }
        ref self.beginPopupId(id, PopupKind.Popup, strId)
    }

    // beginPopupContextWindow opens a popup when button is released over
    // the window being laid out (over an item too, unless overItems is
    // false), and begins it.
    fn beginPopupContextWindow(ref self, view str strId, int button, bool overItems) : bool {
        if button < 0 { return false; }
        let reg = self.region();
        let winId = reg.layer < 0 ? 0 : self.windows[reg.layer].id;
        let id = self.id(strId.isEmpty() ? "#window_context" : strId);
        if self.released[button] && winId != 0 && self.hoveredWin == winId && (overItems || self.hot == 0) {
            ref self.openPopupRef(PopupRef { id: id });
        }
        ref self.beginPopupId(id, PopupKind.Popup, strId)
    }

    // beginPopupContextVoid: the same over no window at all.
    fn beginPopupContextVoid(ref self, view str strId, int button) : bool {
        if button < 0 { return false; }
        let id = self.id(strId.isEmpty() ? "#void_context" : strId);
        if self.released[button] && self.hoveredWin == 0 { ref self.openPopupRef(PopupRef { id: id }); }
        ref self.beginPopupId(id, PopupKind.Popup, strId)
    }

    // ---------------------------------------------------------------- tooltips

    fn beginTooltip(ref self) {
        // the item the tooltip is about stays the last item after it
        ref self.savedItems.push(SavedItem { rect: self.lastItem, id: self.lastId, hovered: self.lastHovered });
        let name = "##Tooltip_{self.tooltips}";
        self.tooltips += 1;
        let p = PopupRef { id: hashStr(FNV_OFFSET, name), kind: PopupKind.Tooltip, pos: self.mouse };
        ref self.beginFloat(self.popupLevel() - 1, p, name, window.AccessRole.Tooltip);
    }

    // beginTooltipAt is a tooltip beside anchor rather than the mouse: under
    // it, or over it where there is no room below, so it never covers it.
    fn beginTooltipAt(ref self, Rect anchor) {
        ref self.savedItems.push(SavedItem { rect: self.lastItem, id: self.lastId, hovered: self.lastHovered });
        let name = "##Tooltip_{self.tooltips}";
        self.tooltips += 1;
        let p = PopupRef { id: hashStr(FNV_OFFSET, name), kind: PopupKind.Tooltip, pos: self.mouse, anchor: anchor, atAnchor: true };
        ref self.beginFloat(self.popupLevel() - 1, p, name, window.AccessRole.Tooltip);
    }

    fn endTooltip(ref self) {
        let n = self.popupBegun.len() - 1;
        if n < 0 || !self.popupBegun[n].tooltip { panic("ui: endTooltip without beginTooltip"); }
        ref self.endFloat();
        let s = self.savedItems[self.savedItems.len() - 1];
        ref self.savedItems.pop();
        self.lastItem = s.rect;
        self.lastId = s.id;
        self.lastHovered = s.hovered;
    }

    fn setTooltip(ref self, view str text) {
        ref self.beginTooltip();
        ref self.label(text);
        ref self.endTooltip();
    }

    // itemHoveredFor is whether the last item has been hovered, and the
    // mouse still, for delay seconds.
    fn itemHoveredFor(view self, f32 delay) : bool {
        if !self.lastHovered { return false; }
        let d = f64(delay) - 0.0001;
        if self.time - self.mouseMoved < d { return false; }
        self.lastId == 0 || (self.hoverId == self.lastId && self.time - self.hoverStart >= d)
    }

    // ---------------------------------------------------------------- menus

    // beginMenuBar starts filling the menu bar of the window being laid
    // out (one with WindowOptions { menuBar: true }).
    fn beginMenuBar(ref self) : bool {
        let reg = self.region();
        if reg.layer < 0 || reg.id != self.windows[reg.layer].id || !self.windows[reg.layer].opts.menuBar || reg.cols > 0 {
            panic("ui: beginMenuBar outside a window with WindowOptions \{ menuBar: true \}");
        }
        let wi = reg.layer;
        let t = self.theme;
        let r = self.windows[wi].rect;
        let bar = Rect.new(r.x + t.border, r.y + self.winTitleH(self.windows[wi]), r.w - 2.0 * t.border, self.frameH());
        ref self.beginBar(wi, bar);
        true
    }

    fn beginBar(ref self, int wi, Rect bar) {
        let id = self.id("##menubar");
        ref self.ids.push(id);
        ref self.windows[wi].list.setClip(bar.intersect(self.windows[wi].rect));
        let x = bar.x + max(self.theme.windowPad - self.theme.spacingX, 0.0);
        ref self.regions.push(Region {
            id: id, layer: wi, clip: bar, left: x, right: bar.right(), top: bar.y, cursorY: bar.y, maxY: bar.y,
            bar: true, lineX: x,
        });
        let an = ref self.accessItem(id, window.AccessRole.MenuBar, "", bar);
        ref self.accessOpen(an);
    }

    fn endMenuBar(ref self) {
        let reg = self.region();
        if !reg.bar { panic("ui: endMenuBar without beginMenuBar"); }
        ref self.regions.pop();
        ref self.windows[reg.layer].list.popClip();
        ref self.ids.pop();
        ref self.accessClose();
    }

    // beginMainMenuBar starts a menu bar across the top of the display,
    // above every window; the background's items go under it.
    fn beginMainMenuBar(ref self) : bool {
        let t = self.theme;
        let r = Rect.new(0.0, 0.0, f32(self.width), self.frameH());
        ref self.beginOverlay("##MainMenuBar", r, true);
        ref self.fillRect(r, t.menuBarBg);
        let wi = self.region().layer;
        ref self.beginBar(wi, r);
        // the background's items start under the bar
        if self.regions[0].cursorY < r.bottom() + t.windowPad && self.regions[0].maxY <= self.regions[0].top {
            self.regions[0].top = r.bottom() + t.windowPad;
            self.regions[0].cursorY = r.bottom() + t.windowPad;
            self.regions[0].maxY = r.bottom() + t.windowPad;
        }
        true
    }

    fn endMainMenuBar(ref self) {
        ref self.endMenuBar();
        ref self.endOverlay();
    }

    // barItem places an item of a menu bar: its text with spacing on each side.
    fn barItem(ref self, view str text) : Rect {
        let n = self.regions.len() - 1;
        let reg = self.regions[n];
        let w = (ref self.textW(text)) + 2.0 * self.theme.spacingX;
        let r = Rect.new(reg.lineX, reg.top, w, reg.clip.h);
        self.regions[n].lineX = r.right();
        self.regions[n].maxX = max(reg.maxX, r.right());
        self.lastItem = r;
        r
    }

    // menuRow places a row of a menu: the label, a shortcut's column, and
    // room on the right for a check mark or a submenu's arrow. Labels and
    // shortcuts line up in columns as wide as the menu's widest (last frame).
    fn menuRow(ref self, view str text, view str shortcut) : (Rect, f32) {
        let t = self.theme;
        let tw = ref self.textW(text);
        let sw = shortcut.isEmpty() ? 0.0 : (ref self.textW(shortcut));
        let markW = (self.lineH() * 1.2).floor();
        var lw = tw;
        var scw = sw;
        let k = self.curPopup();
        if k >= 0 {
            var b = self.popupBegun.len() - 1;
            while b >= 0 && self.popupBegun[b].tooltip { b -= 1; }
            self.popupBegun[b].labelW = max(self.popupBegun[b].labelW, tw);
            self.popupBegun[b].shortcutW = max(self.popupBegun[b].shortcutW, sw);
            lw = max(lw, self.popups[k].labelW);
            scw = max(scw, self.popups[k].shortcutW);
        }
        let natural = lw + (scw > 0.0 ? t.spacingX * 2.0 + scw : 0.0) + t.spacingX + markW;
        let r = ref self.placeSpan(natural, self.lineH());
        (r, scw)
    }

    // rowHighlight is a selectable row's highlighted area: the row widened
    // by half the spacing around it, so neighbours' highlights meet.
    fn rowHighlight(view self, view Rect r) : Rect {
        let t = self.theme;
        let hx = (t.spacingX * 0.5).floor();
        let hy = (t.spacingY * 0.5).floor();
        Rect.new(r.x - hx, r.y - hy, r.w + 2.0 * hx, r.h + 2.0 * hy)
    }

    // menuHover: a row of a menu is hovered. A submenu's row opens its
    // submenu; another row closes the open one, unless the mouse is on its
    // way to it (inside the triangle from where it was to the submenu's
    // near edge).
    fn menuHover(ref self, u32 id, bool isMenu, Rect row) : bool {
        if self.curPopup() < 0 { return false; }
        let cl = self.popupLevel();
        let childOpen = self.popups.len() > cl && self.popups[cl].kind == PopupKind.Menu;
        let mine = childOpen && self.popups[cl].id == id;
        if childOpen && !mine && self.towardMenu(cl) { return false; }
        if childOpen && !mine { ref self.closePopupsTo(cl); }
        isMenu && !mine
    }

    fn towardMenu(view self, int cl) : bool {
        let wi = self.findWindow(self.popups[cl].id);
        if wi < 0 || self.windows[wi].lastFrame != self.frame - 1 { return false; }
        let c = self.windows[wi].rect;
        let a = self.prevMouse;
        let left = c.x >= a.x;
        let ex = left ? c.x : c.right();
        let p = self.mouse;
        if left ? p.x <= a.x : p.x >= a.x { return false; }
        inTriangle(p, a, vec2(ex, c.y), vec2(ex, c.bottom()))
    }

    // beginMenu is a menu: an item of a menu bar, opened by a click (or by
    // hovering once another of the bar's menus is open), or a row of a
    // menu, opened by hovering it. It begins the menu's popup while open.
    fn beginMenu(ref self, view str label, bool enabled) : bool {
        let id = self.id(label);
        let text = shown(label);
        let t = self.theme;
        let reg = self.region();
        let level = self.popupLevel();
        let open = self.popups.len() > level && self.popups[level].id == id;
        var want = 0;       // 1: open, -1: close
        var fromKeys = false;
        if reg.bar {
            let r = ref self.barItem(text);
            let i = enabled ? ref self.behave(id, r) : Interaction {};
            let barOpen = self.popups.len() > level && self.popups[level].opener == reg.id;
            if i.pressed {
                want = open ? -1 : (self.clickClosed == id ? 0 : 1);
            } else if i.clicked && !open {
                want = 1;
                fromKeys = true;
            } else if i.hovered && barOpen && !open {
                want = 1;
            }
            let an = ref self.accessExpander(id, window.AccessRole.MenuItem, text, r, open);
            if an >= 0 { self.anodes[an].disabled = !enabled; }
            let on = open && want >= 0 || want > 0;
            if on || i.hovered { ref self.fillRect(r, on ? t.header : t.headerHover); }
            ref self.drawTextIn(r, r.x + t.spacingX, r.y + t.padY, text, enabled ? t.text : t.textDim);
            if want > 0 {
                ref self.openPopupRef(PopupRef { id: id, kind: PopupKind.Menu, anchor: r, below: true, opener: reg.id, navFirst: fromKeys });
            }
        } else {
            let (r, scw) = ref self.menuRow(text, "");
            let i = enabled ? ref self.behave(id, r) : Interaction {};
            let navOn = enabled ? ref self.navItem(id, true, i.hovered) : false;
            if i.hovered && enabled && ref self.menuHover(id, true, r) { want = 1; }
            if i.clicked && enabled && !open {
                want = 1;
                fromKeys = !i.hovered;
            }
            let an = ref self.accessExpander(id, window.AccessRole.Menu, text, r, open);
            if an >= 0 { self.anodes[an].disabled = !enabled; }
            let hl = self.rowHighlight(r);
            let on = open || want > 0;
            if on || i.hovered || navOn { ref self.fillRect(hl, i.hovered || navOn ? t.headerHover : t.header, t.frameRounding); }
            if navOn { ref self.strokeRect(hl, t.navHighlight, t.frameRounding, 1.0); }
            let c = enabled ? t.text : t.textDim;
            ref self.drawText(r.x, r.y, text, c);
            let markW = (self.lineH() * 1.2).floor();
            ref self.drawArrow(r.right() - markW + (self.lineH() * 0.3).floor(), r.y, false, c);
            if want > 0 {
                // beside this row, overlapping the parent menu a little
                let k = self.curPopup();
                var a = Rect.new(r.x, r.y - t.windowPad, r.w, r.h);
                if k >= 0 {
                    let pw = self.findWindow(self.popups[k].id);
                    if pw >= 0 {
                        let pr = self.windows[pw].rect;
                        let o = (4.0 * self.scale).floor();
                        a = Rect.new(pr.x + o, r.y - t.windowPad, pr.w - 2.0 * o, r.h);
                    }
                }
                ref self.openPopupRef(PopupRef { id: id, kind: PopupKind.Menu, anchor: a, navFirst: fromKeys });
            }
        }
        if want < 0 { ref self.closePopupsTo(level); }
        if self.popups.len() <= level || self.popups[level].id != id { return false; }
        ref self.beginPopupId(id, PopupKind.Menu, text)
    }

    fn endMenu(ref self) { ref self.endFloat(); }

    // menuItem is an item of a menu: it reports whether it was picked
    // (clicked, or Enter on it), and then closes the menus it is in.
    // shortcut is shown dimmed on the right (it does nothing by itself);
    // checked shows a check mark.
    fn menuItem(ref self, view str label, view str shortcut, bool checked, bool enabled, bool toggle = false) : bool {
        let id = self.id(label);
        let text = shown(label);
        let t = self.theme;
        let reg = self.region();
        var picked = false;
        if reg.bar {
            let r = ref self.barItem(text);
            let i = enabled ? ref self.behave(id, r) : Interaction {};
            if i.hovered || checked { ref self.fillRect(r, i.held ? t.headerActive : (i.hovered ? t.headerHover : t.header)); }
            ref self.drawTextIn(r, r.x + t.spacingX, r.y + t.padY, text, enabled ? t.text : t.textDim);
            picked = i.clicked && enabled;
            ref self.accessMenuItem(id, text, shortcut, r, checked, enabled, toggle);
            return picked;
        }
        let (r, scw) = ref self.menuRow(text, shortcut);
        let i = enabled ? ref self.behave(id, r) : Interaction {};
        let navOn = enabled ? ref self.navItem(id, false, i.hovered) : false;
        if i.hovered && enabled { ref self.menuHover(id, false, r); }
        picked = i.clicked && enabled;
        ref self.accessMenuItem(id, text, shortcut, r, checked, enabled, toggle);
        let hl = self.rowHighlight(r);
        if i.hovered || navOn { ref self.fillRect(hl, i.held ? t.headerActive : t.headerHover, t.frameRounding); }
        if navOn { ref self.strokeRect(hl, t.navHighlight, t.frameRounding, 1.0); }
        let c = enabled ? t.text : t.textDim;
        ref self.drawText(r.x, r.y, text, c);
        let markW = (self.lineH() * 1.2).floor();
        if !shortcut.isEmpty() { ref self.drawText(r.right() - markW - scw, r.y, shortcut, t.textDim); }
        if checked { ref self.drawCheck(r.right() - markW + (self.lineH() * 0.2).floor(), r.y, c); }
        if picked { ref self.closeCurrentPopup(); }
        picked
    }

    fn accessMenuItem(ref self, u32 id, view str text, view str shortcut, Rect r, bool checked, bool enabled, bool toggle) {
        let an = ref self.accessItem(id, window.AccessRole.MenuItem, text, r);
        if an < 0 { return; }
        self.anodes[an].description = shortcut;
        self.anodes[an].disabled = !enabled;
        if toggle || checked { self.anodes[an].checked = checked; }
        if enabled { self.anodes[an].actions = [window.AccessAction.Press]; }
    }

    // drawCheck draws a check mark in a line-tall box at (x, y).
    fn drawCheck(ref self, f32 x, f32 y, Rgba8 c) {
        let s = self.lineH() * 0.8;
        let th = max((s / 5.0).floor(), 1.0);
        let px = x;
        let py = y + (self.lineH() - s) * 0.5;
        let third = s / 3.0;
        let bx = px + third;
        let by = py + s - third * 0.5;
        ref self.stroke([vec2(bx - third, by - third), vec2(bx, by), vec2(bx + third * 2.0, by - third * 2.0)], c, th, false);
    }
}

// inTriangle is whether p is inside the triangle abc (either winding).
fn inTriangle(vec2 p, vec2 a, vec2 b, vec2 c) : bool {
    let d1 = (p.x - b.x) * (a.y - b.y) - (a.x - b.x) * (p.y - b.y);
    let d2 = (p.x - c.x) * (b.y - c.y) - (b.x - c.x) * (p.y - c.y);
    let d3 = (p.x - a.x) * (c.y - a.y) - (c.x - a.x) * (p.y - a.y);
    let neg = d1 < 0.0 || d2 < 0.0 || d3 < 0.0;
    let pos = d1 > 0.0 || d2 > 0.0 || d3 > 0.0;
    !(neg && pos)
}
