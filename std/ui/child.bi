// Child regions, as Dear ImGui's BeginChild: a box in the layout with its
// own scroll (the wheel, a scrollbar, and sideways too with
// ChildOptions.horizontal), its own clip, an optional outline and
// padding, and the theme's childBg behind it. Its size is given, or the
// rest of the line and of the region in view (0), or that less some
// pixels (a negative size); autoHeight makes it as tall as its content.
//
//     if gui.beginChild("log", 0.0, -40.0, ui.ChildOptions { border: true }) {
//         for line in log { gui.label(line); }
//     }
//     gui.endChild();         // always, as with Dear ImGui
//     gui.button("Clear");    // in the 40 pixels left below it

// ChildOptions are a child region's look and behaviours.
struct ChildOptions {
    bool border = false;        // an outline (popupBorder), with window padding inside
    bool padding = false;       // window padding without the outline
    bool horizontal = false;    // content wider than it scrolls sideways: a scrollbar at the bottom, Shift+wheel
    bool noScrollbar = false;   // scrolled by the wheel only
    bool autoHeight = false;    // as tall as its content was last frame (h, when above 0, the most)
}

// ChildFrame is a child region being laid out.
struct ChildFrame {
    ChildOptions opts;
    f32 barV;           // its scrollbars' widths this frame (0: none)
    f32 barH;
}

impl State {
    // beginChild starts a child region w x h pixels (0: the rest of the
    // line, or of the region in view below; negative: that less -w or -h)
    // and reports whether any of it shows. End it with endChild either way.
    fn beginChild(ref self, view str label, f32 w, f32 h, ChildOptions opts) : bool {
        let id = self.id(label);
        let t = self.theme;
        let st = self.scrolls.get(id) ?? ScrollState { scroll: 0.0, contentH: 0.0 };
        let pad = opts.border || opts.padding ? t.windowPad : 0.0;
        let bw = opts.border ? t.border : 0.0;
        var width = w;
        if w < 0.0 { width = max(self.avail() + w, 1.0); }
        // where it goes (placed to see, the region put back), for the height left under it
        let n = self.regions.len() - 1;
        let saved = self.regions[n];
        let at = ref self.place(width, 0.0);
        self.regions[n] = saved;
        let rest = max(saved.clip.bottom() - saved.padBottom - at.y, 0.0);
        var height = h;
        if h == 0.0 { height = max(rest, self.frameH()); }
        if h < 0.0 { height = max(rest + h, 1.0); }
        if opts.autoHeight {
            let want = st.contentH > 0.0 ? st.contentH + 2.0 * bw : self.frameH() + 2.0 * pad;
            height = h > 0.0 ? min(want, h) : want;
            if opts.horizontal && st.contentW > at.w - 2.0 * bw { height += t.scrollbar; }
        }
        let outer = ref self.place(width, height);
        let parent = self.region();
        ref self.fillRect(outer, t.childBg, t.childRounding);
        if opts.border { ref self.strokeRect(outer, t.popupBorder, t.childRounding, t.border); }
        // scrollbars where the content was too big last frame
        var barV = 0.0;
        var barH = 0.0;
        if !opts.noScrollbar {
            let innerW = outer.w - 2.0 * bw;
            let innerH = outer.h - 2.0 * bw;
            barV = st.contentH > innerH + 0.5 ? t.scrollbar : 0.0;
            if opts.horizontal {
                barH = st.contentW > innerW - barV + 0.5 ? t.scrollbar : 0.0;
                if barH > 0.0 && barV == 0.0 && st.contentH > innerH - barH + 0.5 { barV = t.scrollbar; }
            }
        }
        let inner = Rect.new(outer.x + bw, outer.y + bw, max(outer.w - 2.0 * bw - barV, 0.0), max(outer.h - 2.0 * bw - barH, 0.0));
        let clip = parent.clip.intersect(inner);
        ref self.ids.push(id);
        let an = ref self.accessItem(id, window.AccessRole.ScrollArea, shown(label), outer);
        ref self.accessOpen(an);
        ref self.pushClip(clip);
        let top = outer.y + pad - st.scroll;
        let left = outer.x + pad - st.scrollX;
        ref self.regions.push(Region {
            id: id, layer: parent.layer, clip: clip, left: left, right: left + max(outer.w - 2.0 * pad - barV, 0.0),
            top: top, cursorY: top, maxY: top, outer: outer, child: true, scrollX: st.scrollX, maxRight: left, maxX: left,
            padBottom: pad,
        });
        ref self.childStack.push(ChildFrame { opts: opts, barV: barV, barH: barH });
        clip.w > 0.0 && clip.h > 0.0
    }

    fn endChild(ref self) {
        let reg = self.region();
        if !reg.child || reg.cols > 0 || self.childStack.len() == 0 {
            panic("ui: endChild without beginChild, or with columns, a table or a region in it not ended");
        }
        let f = self.childStack[self.childStack.len() - 1];
        ref self.childStack.pop();
        ref self.regions.pop();
        ref self.popClip();
        let t = self.theme;
        let outer = reg.outer;
        let pad = reg.padBottom;
        let bw = f.opts.border ? t.border : 0.0;
        var st = self.scrolls.get(reg.id) ?? ScrollState { scroll: 0.0, contentH: 0.0 };
        let contentH = reg.maxY - reg.top + 2.0 * pad;
        let contentW = reg.maxRight - reg.left + 2.0 * pad;
        let layerId = reg.layer < 0 ? 0 : self.windows[reg.layer].id;
        let over = layerId == self.hoveredWin && self.region().clip.contains(self.mouse);
        // sideways first, so that Shift+wheel scrolls it rather than up and down
        if f.opts.horizontal {
            let area = Rect.new(outer.x + bw, outer.y + bw, max(outer.w - 2.0 * bw - f.barV, 0.0), max(outer.h - 2.0 * bw, 0.0));
            st.scrollX = ref self.hScrollbar(hashStr(reg.id, "#hscroll"), area, contentW, st.scrollX, over, !f.opts.noScrollbar);
        } else {
            st.scrollX = 0.0;
        }
        let area = Rect.new(outer.x, outer.y, outer.w, outer.h - f.barH);
        if f.opts.noScrollbar {
            let maxScroll = max(contentH - area.h, 0.0);
            var s = st.scroll;
            if over && self.wheel != 0.0 && !self.wheelUsed && maxScroll > 0.0 && area.contains(self.mouse) {
                s -= self.wheel * self.lineH() * 3.0;
                self.wheelUsed = true;
            }
            st.scroll = s.clampTo(0.0, maxScroll).floor();
        } else {
            st.scroll = ref self.scrollbar(hashStr(reg.id, "#scroll"), area, contentH, st.scroll, over, 0.0);
        }
        st.contentH = contentH;
        st.contentW = contentW;
        ref self.scrolls.set(reg.id, st);
        self.lastItem = outer;
        self.lastId = reg.id;
        ref self.ids.pop();
        ref self.accessClose();
    }

    // hScrollbar is scrollbar's sideways twin, along the bottom of area:
    // dragged, or Shift+wheel (or a sideways wheel) over area; shown false
    // scrolls without drawing it. It returns the scroll offset.
    fn hScrollbar(ref self, u32 id, Rect area, f32 contentW, f32 scroll, bool hovered, bool shown) : f32 {
        let t = self.theme;
        let maxScroll = max(contentW - area.w, 0.0);
        var s = scroll;
        let d = self.wheelX != 0.0 ? self.wheelX : (self.shift ? self.wheel : 0.0);
        if hovered && d != 0.0 && !self.wheelUsed && maxScroll > 0.0 && area.contains(self.mouse) {
            s -= d * self.lineH() * 3.0;
            self.wheelUsed = true;
        }
        s = s.clampTo(0.0, maxScroll).floor();
        if maxScroll <= 0.0 { return 0.0; }
        if !shown { return s; }
        let track = Rect.new(area.x, area.bottom() - t.scrollbar, area.w, t.scrollbar);
        let grabW = max((track.w * track.w / contentW).floor(), t.grab);
        let room = track.w - grabW;
        let grabX = track.x + (room * s / maxScroll).floor();
        let i = ref self.behave(id, track);
        if i.pressed {
            let onGrab = self.mouse.x >= grabX && self.mouse.x < grabX + grabW;
            self.dragOffset = vec2(onGrab ? self.mouse.x - grabX : (grabW * 0.5).floor(), 0.0);
        }
        if i.held && room > 0.0 {
            let p = (self.mouse.x - self.dragOffset.x - track.x) / room;
            s = (p.clampTo(0.0, 1.0) * maxScroll).floor();
        }
        let gx = track.x + (room * s / maxScroll).floor();
        ref self.fillRect(track, t.scrollbarBg, t.scrollbarRounding);
        let gc = i.held ? t.scrollbarGrabActive : (i.hovered ? t.scrollbarGrabHover : t.scrollbarGrab);
        ref self.fillRect(Rect.new(gx + 2.0, track.y + 2.0, grabW - 4.0, track.h - 4.0), gc, t.scrollbarRounding);
        s
    }

    // childScroll is the child region's (by its id) scroll offsets, and
    // setChildScroll moves them (clamped when it is next ended).
    fn childScroll(view self, u32 id) : vec2 {
        let st = self.scrolls.get(id) ?? ScrollState { scroll: 0.0, contentH: 0.0 };
        vec2(st.scrollX, st.scroll)
    }

    fn setChildScroll(ref self, u32 id, vec2 at) {
        var st = self.scrolls.get(id) ?? ScrollState { scroll: 0.0, contentH: 0.0 };
        st.scrollX = max(at.x, 0.0);
        st.scroll = max(at.y, 0.0);
        ref self.scrolls.set(id, st);
    }
}
