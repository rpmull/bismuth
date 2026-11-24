// Combo boxes, selectables and multi-selection, as Dear ImGui has them.
//
// A combo box is a field showing the current choice with an arrow; a
// click opens a popup under it (as wide as the field, at most eight rows
// tall, scrolling past that) holding whatever beginCombo's caller puts
// there, usually selectables; combo() is one over a list of strings.
// A selectable is a row of text highlighted when hovered or selected; in
// a popup, picking one closes it. Selection keeps which rows of a list are
// selected, by index, with Ctrl and Shift clicks as a file list has them:
//
//     if gui.beginCombo("Shading", names[shading]) {
//         for i, n in names {
//             if gui.selectable(n, i == shading) { shading = i; }
//         }
//         gui.endCombo();
//     }
//     for i, e in entities {
//         gui.selectableMulti("{e.name}##{i}", i, ref selection);
//     }

// SelectableOptions are a selectable's behaviours; the defaults are a plain row.
struct SelectableOptions {
    bool spanColumns = false;       // in a table or columns: the whole row, all its cells
    bool allowDoubleClick = false;  // also report the second click of a double click
    bool dontClosePopups = false;   // in a popup: picking it leaves the popup open
    bool disabled = false;          // dimmed, and can't be picked
}

// Selection is which items of a list (by index) are selected, and the
// anchor that Shift-clicks select a range from.
struct Selection {
    Map<int, bool> items = Map<int, bool>();
    int anchor = -1;        // the last item clicked without Shift
    int focus = -1;         // the last item clicked or moved to

    fn has(view self, int i) : bool { self.items.get(i) ?? false }

    fn set(ref self, int i, bool on) {
        if on {
            ref self.items.set(i, true);
        } else {
            ref self.items.remove(i);
        }
    }

    fn clear(ref self) { ref self.items.clear(); }

    fn count(view self) : int { self.items.len() }

    // list is the selected indices, in order.
    fn list(view self) : List<int> {
        var out = self.items.keys();
        ref out.sort();
        out
    }

    fn selectAll(ref self, int count) {
        for i in 0..count { ref self.items.set(i, true); }
    }

    // click applies a click on item i: alone it selects only i; with
    // ctrl it toggles i; with shift it selects from the anchor to i
    // (adding to the selection with ctrl too, replacing it without).
    fn click(ref self, int i, bool ctrl, bool shift) {
        if shift && self.anchor >= 0 {
            if !ctrl { ref self.items.clear(); }
            let a = min(self.anchor, i);
            let b = max(self.anchor, i);
            for k in a..=b { ref self.items.set(k, true); }
        } else if ctrl {
            ref self.set(i, !self.has(i));
            self.anchor = i;
        } else {
            ref self.items.clear();
            ref self.items.set(i, true);
            self.anchor = i;
        }
        self.focus = i;
    }

    // moveTo moves to item i from the keyboard, as click does with the
    // same keys but with ctrl only moving the focus.
    fn moveTo(ref self, int i, bool ctrl, bool shift) {
        if ctrl && !shift {
            self.focus = i;
            return;
        }
        if !shift { self.anchor = i; }
        ref self.click(i, false, shift);
    }
}

impl State {
    // ---------------------------------------------------------------- selectables

    // spanRow is the current row of a table or columns, for a selectable
    // that spans them, or null outside one.
    fn spanRow(view self) : Rect? {
        let r = self.region();
        let k = self.curTable();
        if r.cols == 0 && k >= 0 && self.tableStack[k].rowOpen {
            let rh = self.tableStack[k].rowH;
            let h = rh > 0.0 ? rh : self.lineH() + 2.0 * self.theme.cellPadY;
            return Rect.new(self.tableStack[k].outer.x, self.tableStack[k].rowY, self.tableStack[k].innerW, h);
        }
        if r.cols == 0 { return null; }
        let h = r.rowH > 0.0 ? r.rowH : self.lineH() + 2.0 * r.cellY;
        Rect.new(r.left + r.indent, r.rowY, r.colW * f32(r.cols), h)
    }

    fn selectable(ref self, view str label, bool selected, SelectableOptions opts, f32 w, f32 h) : bool {
        let id = self.id(label);
        let text = shown(label);
        let t = self.theme;
        let tw = ref self.textW(text);
        let height = max(h, self.lineH());
        let span = opts.spanColumns ? self.spanRow() : null;
        let r = w > 0.0 ? ref self.place(w, height) : ref self.placeSpan(tw, height);
        var hit = self.rowHighlight(r);
        if span != null { hit = Rect.new(span.x, r.y - (t.spacingY * 0.5).floor(), span.w, r.h + 2.0 * (t.spacingY * 0.5).floor()); }
        // in a beginTableWith cell, spanning the row reaches past the cell's clip
        let cellClip = span != null ? ref self.widenCellClip() : null;
        let i = opts.disabled ? Interaction {} : ref self.behave(id, hit);
        self.lastItem = r;
        let navOn = opts.disabled ? false : ref self.navItem(id, false, i.hovered);
        // in a combo or popup, the keyboard starts from the selected row
        let k = self.curPopup();
        if k >= 0 && selected && self.popups[k].navId == 0 { self.popups[k].navId = id; }
        if i.hovered && !opts.disabled { ref self.menuHover(id, false, r); }
        var picked = i.clicked;
        if opts.allowDoubleClick && self.doubleClicked && i.hovered { picked = true; }
        let an = ref self.accessItem(id, window.AccessRole.ListItem, text, r);
        if an >= 0 {
            self.anodes[an].selected = selected;
            self.anodes[an].disabled = opts.disabled;
            if !opts.disabled { self.anodes[an].actions = [window.AccessAction.Press]; }
        }
        if self.visible(hit) {
            if selected || i.hovered || navOn {
                let bg = i.held && i.hovered ? t.headerActive : (i.hovered || navOn ? t.headerHover : t.header);
                ref self.fillRect(hit, bg, t.frameRounding);
            }
            if navOn { ref self.strokeRect(hit, t.navHighlight, t.frameRounding, 1.0); }
            ref self.drawTextIn(r, r.x, r.y + ((r.h - self.lineH()) * 0.5).floor(), text, opts.disabled ? t.textDim : t.text);
        }
        if cellClip != null { ref self.restoreCellClip(cellClip); }
        if picked && k >= 0 && !opts.dontClosePopups { ref self.closeCurrentPopup(); }
        picked
    }

    // selectableMulti is a selectable for item index of a list whose
    // selection is sel: a click selects it alone, Ctrl+click toggles it,
    // Shift+click selects the range from the last click. It reports
    // whether the selection changed.
    fn selectableMulti(ref self, view str label, int index, ref Selection sel, SelectableOptions opts) : bool {
        var o = opts;
        o.dontClosePopups = true;
        if !ref self.selectable(label, sel.has(index), o, 0.0, 0.0) { return false; }
        let before = sel.list();
        ref sel.click(index, self.ctrl || self.cmd, self.shift);
        sel.list() != before
    }

    // multiSelectKeys gives a list of count items selected through sel
    // the keyboard while the mouse is over the window it is in and no
    // field is being edited: Up and Down move (with Shift, selecting the
    // range), Ctrl+A selects all, Escape clears. It reports whether the
    // selection changed.
    fn multiSelectKeys(ref self, ref Selection sel, int count) : bool {
        let reg = self.region();
        let winId = reg.layer < 0 ? 0 : self.windows[reg.layer].id;
        if self.focus != 0 || self.hoveredWin != winId || count <= 0 { return false; }
        let before = sel.list();
        var k = 0;
        while k < self.events.len() {
            var used = true;
            match self.events[k] {
                Key(key, shift, ctrl, cmd) => {
                    let short = ctrl || cmd;
                    match key {
                        Down => ref sel.moveTo(min(sel.focus + 1, count - 1), short, shift),
                        Up => ref sel.moveTo(max(sel.focus - 1, 0), short, shift),
                        Home => ref sel.moveTo(0, short, shift),
                        End => ref sel.moveTo(count - 1, short, shift),
                        A => if short { ref sel.selectAll(count); } else { used = false; },
                        Escape => ref sel.clear(),
                        _ => { used = false; },
                    }
                },
                Text(t) => { used = false; },
            }
            if used { ref self.events.remove(k); } else { k += 1; }
        }
        sel.list() != before
    }

    // ---------------------------------------------------------------- combo boxes

    // comboFrame places a combo box's field (its label to the right) and
    // returns the field.
    fn comboFrame(ref self, view str label) : Rect {
        let text = shown(label);
        let t = self.theme;
        let tw = text.isEmpty() ? 0.0 : (ref self.textW(text)) + t.spacingX;
        let fw = ref self.itemWidth(tw, 2.0 * self.frameH());
        let r = ref self.place(fw + tw, self.frameH());
        if !text.isEmpty() && self.visible(r) { ref self.drawText(r.x + fw + t.spacingX, r.y + t.padY, text, t.text); }
        Rect.new(r.x, r.y, fw, r.h)
    }

    // beginCombo is a combo box showing preview; a click opens its popup
    // under it, and it reports whether the popup is open: then its items
    // follow, up to endCombo. heightItems is how many rows show before it
    // scrolls.
    fn beginCombo(ref self, view str label, view str preview, int heightItems = 8) : bool {
        let id = self.id(label);
        let t = self.theme;
        let f = ref self.comboFrame(label);
        let i = ref self.behave(id, f);
        let level = self.popupLevel();
        let open = self.popups.len() > level && self.popups[level].id == id;
        var want = 0;
        if i.pressed {
            want = open ? -1 : (self.clickClosed == id ? 0 : 1);
        } else if i.clicked && !open {
            want = 1;
        }
        let rows = f32(max(heightItems, 1));
        let maxH = (self.lineH() + t.spacingY) * rows - t.spacingY + 2.0 * t.windowPad;
        if want > 0 {
            ref self.openPopupRef(PopupRef { id: id, kind: PopupKind.Combo, anchor: f, minW: f.w, maxH: maxH, navFirst: !i.hovered });
        }
        if want < 0 { ref self.closePopupsTo(level); }
        let isOpen = self.popups.len() > level && self.popups[level].id == id;
        let an = ref self.accessExpander(id, window.AccessRole.ComboBox, shown(label), f, isOpen);
        if an >= 0 { self.anodes[an].value = preview; }
        if self.visible(f) {
            let arrowW = self.frameH();
            let hot = i.hovered || isOpen;
            ref self.drawFrame(f, hot ? t.frameBgHover : t.frameBg);
            let ar = Rect.new(f.right() - arrowW, f.y, arrowW, f.h);
            ref self.fillRect(ar, hot ? t.buttonHover : t.button, t.frameRounding, Corners.right());
            let s = (self.lineH() * 0.25).floor();
            ref self.drawArrow(ar.x + (arrowW * 0.5).floor() - s, f.y + t.padY, true, t.text);
            ref self.drawTextIn(Rect.new(f.x, f.y, f.w - arrowW, f.h), f.x + t.padX, f.y + t.padY, preview, t.text);
        }
        self.lastItem = f;
        if !isOpen { return false; }
        // the combo's popup: as wide as the field, sized each frame
        self.popups[level].minW = f.w;
        self.popups[level].maxH = maxH;
        self.popups[level].anchor = f;
        ref self.beginPopupId(id, PopupKind.Combo, label)
    }

    fn endCombo(ref self) { ref self.endFloat(); }

    // combo is a combo box choosing one of items: current is the chosen
    // one's index (-1: none). It reports whether it changed.
    fn combo(ref self, view str label, ref int current, view List<str> items, int heightItems = 8) : bool {
        let preview = current >= 0 && current < items.len() ? items[current] : "";
        var changed = false;
        if ref self.beginCombo(label, preview, heightItems) {
            for i in 0..items.len() {
                ref self.pushId("{i}");
                if ref self.selectable(items[i], i == current, SelectableOptions {}, 0.0, 0.0) && i != current {
                    current = i;
                    changed = true;
                }
                ref self.popId();
            }
            ref self.endCombo();
        }
        changed
    }
}
