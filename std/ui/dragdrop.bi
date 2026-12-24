// Drag and drop, as Dear ImGui has it. After an item, beginDragDropSource
// reports whether it is being dragged (held, and moved past the theme's
// dragThreshold): then setDragDropPayload gives what it carries, a kind
// (a name of your own) and bytes (or a value, setDragDropPayloadValue),
// and the items up to endDragDropSource show in a tooltip at the mouse.
// After an item that takes drops, beginDragDropTarget reports whether a
// drag is over it: then acceptDragDropPayload with the kinds it takes
// gives the payload when it is dropped there, outlining the item (the
// theme's dragDropTarget) while a payload it takes is over it.
//
//     gui.selectable(asset.name);
//     if gui.beginDragDropSource() {
//         gui.setDragDropPayloadText("asset", asset.path);
//         gui.label(asset.name);
//         gui.endDragDropSource();
//     }
//     gui.button("Material slot");
//     if gui.beginDragDropTarget() {
//         let p = gui.acceptDragDropPayload("asset");
//         if p != null { slot = p.text(); }
//         gui.endDragDropTarget();
//     }
//
// Nested targets under the mouse (a row in a list that takes drops too)
// go to the smallest. A drag ends when the button comes up, dropped on a
// target that took it or on nothing.

import std.encoding.json;

// Payload is what a drag carries, as a target gets it.
struct Payload {
    str kind;
    List<u8> data;
    bool preview = false;    // over a target that takes it, the button still down
    bool delivery = false;   // dropped on the target: act on it now

    // text is the data as text (setDragDropPayloadText's).
    fn text(view self) : str {
        var b = StrBuf.new();
        for x in self.data { ref b.writeByte(x); }
        ref b.take()
    }

    // value is the data as a T, as setDragDropPayloadValue gave it (JSON),
    // or null when it isn't one.
    fn value<T>(view self) : T? { json.decodeBytes<T>(self.data).ok() }
}

// DragDrop is the drag being made, kept between frames.
struct DragDrop {
    bool active = false;
    u32 source = 0;
    str kind = "";
    List<u8> data = List<u8>();
    u32 acceptPrev = 0;          // the target that took the payload last frame
    u32 acceptCur = 0;           // and this frame so far, the smallest
    f32 acceptArea = 0.0;
    bool inSource = false;       // between beginDragDropSource and endDragDropSource
    bool tooltip = false;        // the source's preview tooltip is open
    bool inTarget = false;
    u32 target = 0;
    Rect targetRect = Rect { x: 0.0, y: 0.0, w: 0.0, h: 0.0 };
}

impl State {
    // dragItemId is the last item's id, or for one without (a label, an
    // image) one made from where it is.
    fn dragItemId(view self, view str what) : u32 {
        if self.lastId != 0 { return self.lastId; }
        let r = self.lastItem;
        self.id("##{what}{int(r.x)},{int(r.y)},{int(r.w)},{int(r.h)}")
    }

    // beginDragDropSource reports whether the last item is being dragged:
    // pressed and moved past dragThreshold, or the drag it began. Then set
    // the payload, and lay out its preview (in a tooltip, unless noPreview)
    // up to endDragDropSource.
    fn beginDragDropSource(ref self, bool noPreview) : bool {
        if self.dnd.inSource { panic("ui: beginDragDropSource inside another"); }
        let id = self.dragItemId("dragsource");
        if self.lastId == 0 {
            // an item without an id becomes one that can be held down
            let r = self.lastItem;
            let h = self.lastHovered;
            ref self.behave(id, r);
            self.lastHovered = h || self.lastHovered;
        }
        if self.dnd.active {
            if self.dnd.source != id { return false; }
        } else {
            if self.active != id || !self.down[0] { return false; }
            if (self.mouse - self.lastPressPos).length < self.theme.dragThreshold { return false; }
            self.dnd = DragDrop { active: true, source: id };
        }
        self.dnd.inSource = true;
        self.dnd.tooltip = !noPreview;
        if !noPreview { ref self.beginTooltip(); }
        true
    }

    // setDragDropPayload sets what the drag carries: a kind (what targets
    // ask for) and bytes.
    fn setDragDropPayload(ref self, view str kind, List<u8> data) {
        if !self.dnd.inSource { panic("ui: setDragDropPayload outside beginDragDropSource"); }
        self.dnd.kind = kind;
        self.dnd.data = data;
    }

    fn endDragDropSource(ref self) {
        if !self.dnd.inSource { panic("ui: endDragDropSource without beginDragDropSource"); }
        if self.dnd.tooltip { ref self.endTooltip(); }
        self.dnd.inSource = false;
        self.dnd.tooltip = false;
    }

    // beginDragDropTarget reports whether a drag (not the last item's own)
    // is over the last item; then acceptDragDropPayload, up to
    // endDragDropTarget.
    fn beginDragDropTarget(ref self) : bool {
        let id = self.dragItemId("droptarget");
        ref self.beginDragDropTargetAt(id, self.lastItem)
    }

    // beginDragDropTargetAt is beginDragDropTarget over r, with id: a drop
    // anywhere on a panel, with no item needed.
    fn beginDragDropTargetAt(ref self, u32 id, Rect r) : bool {
        if self.dnd.inTarget { panic("ui: beginDragDropTarget inside another"); }
        if !self.dnd.active || id == self.dnd.source || !self.hoverable(r) { return false; }
        self.dnd.inTarget = true;
        self.dnd.target = id;
        self.dnd.targetRect = r;
        true
    }

    // acceptDragDropPayload takes the drag's payload if it is of kind: it
    // returns it when dropped here (delivery), or with beforeDelivery every
    // frame it is over the target (preview), and outlines the target
    // while it is, unless noHighlight. Else null.
    fn acceptDragDropPayload(ref self, view str kind, bool beforeDelivery, bool noHighlight) : Payload? {
        if !self.dnd.inTarget { panic("ui: acceptDragDropPayload outside beginDragDropTarget"); }
        if self.dnd.kind != kind { return null; }
        let r = self.dnd.targetRect;
        let id = self.dnd.target;
        // of nested targets, the smallest takes it
        let area = r.w * r.h;
        if self.dnd.acceptCur != 0 && area > self.dnd.acceptArea { return null; }
        self.dnd.acceptCur = id;
        self.dnd.acceptArea = area;
        let was = self.dnd.acceptPrev == id;
        let delivery = was && !self.down[0];
        if was && !noHighlight {
            let t = self.theme;
            let d = (3.0 * self.scale).floor();
            let box = Rect.new(r.x - d, r.y - d, r.w + 2.0 * d, r.h + 2.0 * d);
            ref self.strokeRect(box, t.dragDropTarget, 0.0, max((2.0 * self.scale).round(), 1.0));
        }
        if !delivery && !beforeDelivery { return null; }
        Payload { kind: self.dnd.kind, data: self.dnd.data, preview: was, delivery: delivery }
    }

    fn endDragDropTarget(ref self) {
        if !self.dnd.inTarget { panic("ui: endDragDropTarget without beginDragDropTarget"); }
        self.dnd.inTarget = false;
    }

    // dragDropPayload is the payload being dragged, if any (to show where
    // it may be dropped).
    fn dragDropPayload(view self) : Payload? {
        if !self.dnd.active || self.dnd.kind.isEmpty() { return null; }
        Payload { kind: self.dnd.kind, data: self.dnd.data }
    }

    // dragDropEndFrame, at the end of a frame: this frame's target is the
    // one that takes the drop next frame, and a drag ends once the button
    // is up (after the frame that delivered it).
    fn dragDropEndFrame(ref self) {
        if self.dnd.inSource || self.dnd.inTarget { panic("ui: endFrame inside a drag and drop source or target: an endDragDropSource or endDragDropTarget is missing"); }
        if !self.dnd.active { return; }
        self.dnd.acceptPrev = self.dnd.acceptCur;
        self.dnd.acceptCur = 0;
        self.dnd.acceptArea = 0.0;
        if !self.down[0] { self.dnd = DragDrop {}; }
    }
}

impl Ui {
    // setDragDropPayloadValue carries value (as JSON), for a target's
    // Payload.value<T>().
    fn setDragDropPayloadValue<T>(view self, str kind, view T value) { ref self.s.setDragDropPayload(kind, json.encode(value).bytes()); }
}
