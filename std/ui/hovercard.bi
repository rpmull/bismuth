// The card a code area shows where the mouse rests: the messages of the
// marks under it, then the program's hover text (CodeOptions.hoverInfo),
// laid out to a readable width.
//
// A mark's message is a line of prose; a leading `word:` (`error:`,
// `warning:`) is drawn in the mark's colour, beside a bar of it. The hover
// text is a small subset of Markdown, which is what language servers send:
// ``` fenced code (coloured by the area's highlighter), `inline code`,
// **strong**, [links](target) (their text), `---` rules, `- ` lists and
// `#` headings. Paragraphs are lines joined until a blank line; what comes
// before the first rule, after a code block (a signature's notes), is drawn
// dim. Anything else is shown as it is.

// HoverNote is a message a hover card shows above its text, beside a bar of
// its colour: a diagnostic where the mouse rests.
struct HoverNote {
    str message;
    Rgba8 color;
}

// Piece is a run of one colour; chip draws it on a tinted background.
priv struct Piece {
    str text;
    Rgba8 color;
    bool chip = false;
}

priv struct CardText {
    f32 x;
    f32 y;
    str text;
    Rgba8 color;
}

priv struct CardRect {
    f32 x;
    f32 y;
    f32 w;          // < 0: to the card's right edge
    f32 h;
    Rgba8 color;
    f32 rounding = 0.0;
}

// Card is a laid-out card: what to draw, from its top left, and its size.
priv struct Card {
    List<CardText> texts = List<CardText>();
    List<CardRect> rects = List<CardRect>();
    f32 w = 0.0;
    f32 h = 0.0;
    List<str> spoken = List<str>();   // its text without the styling, a block a line: its accessibility label
}

// the colours a card's prose is drawn in
priv struct Inks {
    Rgba8 text;
    Rgba8 strong;
    Rgba8 code;
    Rgba8 link;
}

priv fn isFence(view str t) : bool { t.startsWith("```") || t.startsWith("~~~") }

priv fn isRule(view str t) : bool {
    if t.len() < 3 { return false; }
    let c = t.byteAt(0);
    if c != 45 && c != 42 && c != 95 { return false; }
    for i in 0..t.len() {
        let b = t.byteAt(i);
        if b != c && b != 32 { return false; }
    }
    true
}

// the text after a list item's marker (`- `, `* `, `+ `, `1. `), or null
priv fn bulletText(view str t) : str? {
    if t.len() >= 2 && (t.byteAt(0) == 45 || t.byteAt(0) == 42 || t.byteAt(0) == 43) && t.byteAt(1) == 32 {
        return t.sub(2, t.len()).trimStart();
    }
    var i = 0;
    while i < t.len() && t.byteAt(i) >= 48 && t.byteAt(i) <= 57 { i += 1; }
    if i > 0 && i + 1 < t.len() && (t.byteAt(i) == 46 || t.byteAt(i) == 41) && t.byteAt(i + 1) == 32 {
        return t.sub(i + 2, t.len()).trimStart();
    }
    null
}

priv fn headingText(view str t) : str? {
    var i = 0;
    while i < t.len() && t.byteAt(i) == 35 { i += 1; }
    if i == 0 || i > 6 || i >= t.len() || t.byteAt(i) != 32 { return null; }
    t.sub(i + 1, t.len()).trim()
}

// Words is prose split where it may wrap: each word is the pieces drawn
// side by side, and words are drawn a space apart.
priv struct Words {
    List<List<Piece>> words = List<List<Piece>>();
    List<Piece> cur = List<Piece>();
    StrBuf run = StrBuf.new();
    Rgba8 runColor = rgba(0, 0, 0, 0);
    bool runChip = false;

    fn flushRun(ref self) {
        if self.run.len() > 0 {
            ref self.cur.push(Piece { text: ref self.run.take(), color: self.runColor, chip: self.runChip });
        }
    }

    fn put(ref self, view str s, Rgba8 c, bool chip) {
        if self.run.len() > 0 && (c != self.runColor || chip != self.runChip) { ref self.flushRun(); }
        self.runColor = c;
        self.runChip = chip;
        ref self.run.write(s);
    }

    fn space(ref self) {
        ref self.flushRun();
        if self.cur.len() > 0 {
            ref self.words.push(self.cur);
            self.cur = List<Piece>();
        }
    }

    fn done(ref self) : List<List<Piece>> {
        ref self.space();
        self.words
    }
}

// inlineWords splits a paragraph of Markdown prose into words, styled.
priv fn inlineWords(view str s, Rgba8 base, view Inks ink) : List<List<Piece>> {
    var w = Words {};
    var strong = false;
    var i = 0;
    while i < s.len() {
        let c = s.byteAt(i);
        let color = strong ? ink.strong : base;
        if c == 32 || c == 9 || c == 10 {
            ref w.space();
            i += 1;
        } else if c == 92 && i + 1 < s.len() && s.byteAt(i + 1) != 32 {
            // \x: x as it is
            let n = utf8Next(s, i + 1);
            ref w.put(s.sub(i + 1, n), color, false);
            i = n;
        } else if c == 96 {
            // `code`, or ``code with ` in it``
            var ticks = 0;
            while i + ticks < s.len() && s.byteAt(i + ticks) == 96 { ticks += 1; }
            let fence = s.sub(i, i + ticks);
            let close = s.sub(i + ticks, s.len()).find(fence);
            if close == null {
                ref w.put(fence, color, false);
                i += ticks;
            } else {
                let code = s.sub(i + ticks, i + ticks + close).trim();
                ref w.put(code, ink.code, true);
                i += 2 * ticks + close;
            }
        } else if c == 42 && i + 1 < s.len() && s.byteAt(i + 1) == 42 {
            strong = !strong;
            i += 2;
        } else if (c == 91 || (c == 33 && i + 1 < s.len() && s.byteAt(i + 1) == 91)) && linkEnd(s, i) > 0 {
            // [text](target) and ![alt](image): the text, in the link colour
            let open = c == 33 ? i + 1 : i;
            let mid = open + (s.sub(open, s.len()).find("](") ?? 0);
            let end = linkEnd(s, i);
            let label = s.sub(open + 1, mid);
            var first = true;
            for part in label.split(" ") {
                if part.isEmpty() { continue; }
                if !first { ref w.space(); }
                ref w.put(part, ink.link, false);
                first = false;
            }
            i = end;
        } else {
            let n = utf8Next(s, i);
            ref w.put(s.sub(i, n), color, false);
            i = n;
        }
    }
    ref w.done()
}

// where a [text](target) starting at i ends (after its `)`), or 0
priv fn linkEnd(view str s, int i) : int {
    let open = s.byteAt(i) == 33 ? i + 1 : i;
    let mid = s.sub(open, s.len()).find("](");
    if mid == null { return 0; }
    let close = s.sub(open + mid + 2, s.len()).find(")");
    if close == null { return 0; }
    open + mid + 2 + close + 1
}

// codeWords colours a line of code by spans (byte ranges of the block's
// text, the line starting at `at`) and splits it at its spaces.
priv fn codeWords(view str line, int at, view List<TextSpan> spans, Rgba8 base) : List<List<Piece>> {
    var w = Words {};
    var k = 0;
    for i in 0..line.len() {
        let b = at + i;
        while k < spans.len() && spans[k].to <= b { k += 1; }
        let color = k < spans.len() && spans[k].from <= b ? spans[k].color : base;
        let c = line.byteAt(i);
        if c == 32 {
            ref w.space();
        } else if c < 128 || c >= 192 {
            let n = utf8Next(line, i);
            ref w.put(line.sub(i, n), color, false);
        }
    }
    ref w.done()
}

impl State {
    // flow lays words out from (x, y), wrapping at maxX (a word wider than
    // the line stays whole), lines after the first from hang; the y under
    // the last line.
    fn flow(ref self, ref Card card, view List<List<Piece>> words, f32 x, f32 y, f32 hang, f32 maxX) : f32 {
        let lh = self.lineH();
        let sp = ref self.textW(" ");
        let chipPad = (3.0 * self.scale).floor();
        var pen = x;
        var row = y;
        var first = true;
        var plain = StrBuf.new();
        for word in words {
            if plain.len() > 0 { ref plain.write(" "); }
            for p in word { ref plain.write(p.text); }
            var ww = 0.0;
            for p in word { ww += (ref self.textW(p.text)) + (p.chip ? 2.0 * chipPad : 0.0); }
            if !first && pen + sp + ww > maxX {
                row += lh;
                pen = hang;
            } else if !first {
                pen += sp;
            }
            for p in word {
                let pw = ref self.textW(p.text);
                if p.chip { pen += chipPad; }
                if p.chip {
                    ref card.rects.push(CardRect {
                        x: pen - chipPad, y: row + 1.0, w: pw + 2.0 * chipPad, h: lh - 2.0,
                        color: mixColor(self.theme.popupBg, self.theme.text, 0.09), rounding: 3.0 * self.scale,
                    });
                }
                ref card.texts.push(CardText { x: pen, y: row, text: p.text, color: p.color });
                pen += pw + (p.chip ? chipPad : 0.0);
            }
            card.w = max(card.w, pen);
            first = false;
        }
        ref card.spoken.push(ref plain.take());
        row + lh
    }

    // hoverCard lays out the card for notes and the Markdown text info,
    // highlight colouring its code blocks.
    fn hoverCard(ref self, view List<HoverNote> notes, view str info, fn(view str) : List<TextSpan> highlight) : Card {
        let t = self.theme;
        let lh = self.lineH();
        let gap = (lh * 0.5).floor();
        let maxX = min(520.0 * self.scale, f32(self.width) * 0.6).floor();
        let ink = Inks {
            text: t.text, strong: t.text,
            code: mixColor(t.text, t.navHighlight, 0.35), link: mixColor(t.text, t.navHighlight, 0.6),
        };
        var card = Card {};
        var y = 0.0;

        // the marks' messages, each once, beside a bar of its colour
        let bar = max((3.0 * self.scale).floor(), 2.0);
        let indent = bar + t.padX;
        var shown = List<str>();
        for m in notes {
            if m.message.isEmpty() || shown.contains(m.message) { continue; }
            ref shown.push(m.message);
            if shown.len() > 1 { y += (gap * 0.5).floor(); }
            let top = y;
            for ln in m.message.lines() {
                let text = ln.trim();
                if text.isEmpty() { continue; }
                // `error: ...`: the severity in the mark's colour
                var words = inlineWords(text, t.text, ink);
                if words.len() > 0 && words[0].len() == 1 && !words[0][0].chip {
                    let w0 = words[0][0].text;
                    if w0.len() > 1 && w0.len() <= 12 && w0.endsWith(":") && w0.byteAt(0) >= 97 && w0.byteAt(0) <= 122 {
                        words[0][0].color = m.color;
                    }
                }
                y = ref self.flow(ref card, words, indent, y, indent, maxX);
            }
            ref card.rects.push(CardRect { x: 0.0, y: top + 2.0, w: bar, h: y - top - 4.0, color: m.color, rounding: bar * 0.5 });
        }

        // the hover text
        if !info.trim().isEmpty() {
            if shown.len() > 0 {
                y += gap;
                ref card.rects.push(CardRect { x: 0.0, y: y, w: -1.0, h: 1.0, color: t.separator });
                y += gap;
            }
            let lines = info.lines();
            var blocks = 0;
            var sawCode = false;
            var sawRule = false;
            var para = StrBuf.new();
            var i = 0;
            while i <= lines.len() {
                let raw = i < lines.len() ? lines[i] : "";
                let tl = raw.trim();
                let ends = i == lines.len() || tl.isEmpty() || isFence(tl) || isRule(tl) || bulletText(tl) != null || headingText(tl) != null;
                if ends && para.len() > 0 {
                    // a paragraph: what comes before the first rule, after
                    // a code block, is the signature's notes
                    if blocks > 0 { y += gap; }
                    let dim = sawCode && !sawRule;
                    y = ref self.flow(ref card, inlineWords(ref para.take(), dim ? t.textDim : t.text, ink), 0.0, y, 0.0, maxX);
                    blocks += 1;
                }
                if i == lines.len() { break; }
                if isFence(tl) {
                    // ``` code ```, on a tinted block across the card
                    var code = StrBuf.new();
                    var k = i + 1;
                    while k < lines.len() && !isFence(lines[k].trim()) {
                        if code.len() > 0 { ref code.write("\n"); }
                        ref code.write(lines[k].replace("\t", "    ").trimEnd());
                        k += 1;
                    }
                    let text = ref code.take();
                    if !text.trim().isEmpty() {
                        if blocks > 0 { y += gap; }
                        let spans = highlight(text);
                        let cpad = (lh * 0.3).floor();
                        let top = y;
                        y += cpad;
                        var at2 = 0;
                        let sp = ref self.textW(" ");
                        for cl in text.lines() {
                            var lead = 0;
                            while lead < cl.len() && cl.byteAt(lead) == 32 { lead += 1; }
                            let x = t.padX + f32(lead) * sp;
                            y = ref self.flow(ref card, codeWords(cl, at2, spans, t.text), x, y, x + 2.0 * sp, maxX - t.padX);
                            at2 += cl.len() + 1;
                        }
                        y += cpad;
                        ref card.rects.push(CardRect {
                            x: 0.0, y: top, w: -1.0, h: y - top,
                            color: mixColor(t.popupBg, t.text, 0.05), rounding: t.frameRounding,
                        });
                        blocks += 1;
                        sawCode = true;
                    }
                    i = k + 1;
                    continue;
                }
                if isRule(tl) {
                    if blocks > 0 {
                        y += gap;
                        ref card.rects.push(CardRect { x: 0.0, y: y, w: -1.0, h: 1.0, color: t.separator });
                        y += gap;
                        blocks = 0;
                    }
                    sawRule = true;
                    i += 1;
                    continue;
                }
                let bt = bulletText(tl);
                if bt != null {
                    // a list item and the lines that continue it
                    var item = StrBuf.new();
                    ref item.write(bt);
                    var k = i + 1;
                    while k < lines.len() {
                        let nt = lines[k].trim();
                        if nt.isEmpty() || isFence(nt) || isRule(nt) || bulletText(nt) != null || headingText(nt) != null { break; }
                        ref item.write(" ");
                        ref item.write(nt);
                        k += 1;
                    }
                    if blocks > 0 { y += (gap * 0.4).floor(); }
                    let dot = "\u{2022}";
                    let dw = ref self.textW(dot);
                    let x = t.padX + dw + t.padX;
                    ref card.texts.push(CardText { x: t.padX, y: y, text: dot, color: t.textDim });
                    y = ref self.flow(ref card, inlineWords(ref item.take(), t.text, ink), x, y, x, maxX);
                    blocks += 1;
                    i = k;
                    continue;
                }
                let ht = headingText(tl);
                if ht != null {
                    if blocks > 0 { y += gap; }
                    y = ref self.flow(ref card, inlineWords(ht, ink.strong, ink), 0.0, y, 0.0, maxX);
                    blocks += 1;
                    i += 1;
                    continue;
                }
                if !tl.isEmpty() {
                    if para.len() > 0 { ref para.write(" "); }
                    ref para.write(tl);
                }
                i += 1;
            }
        }
        card.h = y;
        card
    }

    // drawCard places a laid-out card in the current window and draws it.
    fn drawCard(ref self, view Card card) {
        let r = ref self.place(card.w, card.h);
        ref self.accessItem(0, window.AccessRole.Label, card.spoken.join("\n"), r);
        if !self.visible(r) { return; }
        for q in card.rects {
            let w = q.w < 0.0 ? card.w - q.x : q.w;
            ref self.fillRect(Rect.new(r.x + q.x, r.y + q.y, w, q.h), q.color, q.rounding);
        }
        for q in card.texts { ref self.drawText(r.x + q.x, r.y + q.y, q.text, q.color); }
    }
}
