// Tables and list clippers, as Dear ImGui has them.
//
// beginTableWith starts a table of n columns: tableSetupColumn names and
// sizes them (fixed widths, or stretched to share what is left), then
// rows follow, each cell begun by tableNextColumn (or tableSetColumnIndex)
// and laid out as a region of its own, clipped to its column; a row is as
// tall as its tallest cell. tableHeadersRow is a row of the columns'
// headers; with TableOptions.sortable a click on one sorts by its column
// (Shift adds it to the sort with sortMulti), and tableSortSpecs says how.
// The borders between columns are dragged to resize them (resizable),
// and a double click on one fits a fixed column to its content. With
// scrollY the rows scroll inside the table's height while the header row
// (and freezeRows rows) stays put. rowBg shades every other row, and
// tableSetBgColor colours the current one.
//
//     if gui.beginTableWith("files", 3, ui.TableOptions { resizable: true, sortable: true, rowBg: true, scrollY: true, height: 200.0 }) {
//         gui.tableSetupColumn("Name");
//         gui.tableSetupColumn("Size", ui.ColumnOptions { width: 80.0 });
//         gui.tableSetupColumn("Kind", ui.ColumnOptions { width: 80.0 });
//         let specs = gui.tableSortSpecs();
//         if specs != null && specs.dirty { sortFiles(ref files, specs.specs); }
//         gui.tableHeadersRow();
//         let (first, last) = gui.beginClipper(files.len());
//         for i in first..last {
//             gui.tableNextColumn();
//             gui.selectable(files[i].name, sel == i, ui.SelectableOptions { spanColumns: true });
//             gui.tableNextColumn();
//             gui.label("{files[i].size}");
//             gui.tableNextColumn();
//             gui.label(files[i].kind);
//         }
//         gui.endClipper();
//         gui.endTable();
//     }
//
// A list clipper (beginClipper / endClipper) works in any scrolling
// region, window or table: given how many items there are and how tall
// one is, it says which are in view and stands in for the rest, so only
// those are made.

// TableOptions are a table's behaviours; the defaults are a plain grid of
// stretched columns with no borders.
struct TableOptions {
    bool resizable = false;      // the borders between columns are dragged to resize them
    bool sortable = false;       // a click on a header sorts by its column (tableSortSpecs)
    bool sortMulti = false;      // Shift+click adds a column to the sort
    bool sortTristate = false;   // a third click takes a column out of the sort
    bool rowBg = false;          // rows alternate the theme's tableRowBg and tableRowAlt
    bool borders = false;        // all of the borders below
    bool bordersOuter = false;   // an outline round the table
    bool bordersInnerV = false;  // lines between columns
    bool bordersInnerH = false;  // lines between rows
    bool scrollY = false;        // rows scroll within height; header rows at the top (and freezeRows) stay put
    int freezeRows = 0;          // with scrollY, rows at the top that stay in view
    f32 width = 0.0;             // pixels; 0: the rest of the line
    f32 height = 0.0;            // with scrollY, pixels; 0: down to the bottom of the region in view
}

// ColumnOptions are a column's (tableSetupColumn).
struct ColumnOptions {
    f32 width = 0.0;             // a fixed width in pixels; 0: stretched, sharing what fixed columns leave
    f32 weight = 1.0;            // a stretched column's share
    bool noResize = false;       // its right border can't be dragged
    bool noSort = false;         // its header doesn't sort
    bool defaultSort = false;    // sorted by when the table first shows
    bool preferDescending = false;   // its first click sorts descending
}

// ColumnSort is one column of a table's sort: the first in a list sorts
// first, the next breaks its ties, and so on.
struct ColumnSort {
    int column;
    bool descending = false;
}

// TableSortSpecs is how a sortable table is sorted; dirty is whether that
// changed since tableSortSpecs last said (and the first time).
struct TableSortSpecs {
    List<ColumnSort> specs;
    bool dirty;
}

// TableState is a table's state, kept between frames.
struct TableState {
    int columns = 0;
    List<f32> width = List<f32>();       // fixed columns' widths (-1: stretched)
    List<f32> weight = List<f32>();      // stretched columns' shares
    List<f32> contentW = List<f32>();    // the width each column's items wanted last frame
    List<ColumnSort> sort = List<ColumnSort>();
    bool sortInit = false;
    bool sortDirty = true;
    f32 scroll = 0.0;
    f32 contentH = 0.0;     // the scrolled rows' height last frame
    f32 frozenH = 0.0;      // the rows kept at the top, last frame
    f32 height = 0.0;       // the table's height last frame
}

// TableFrame is a table being laid out.
struct TableFrame {
    u32 id;
    int columns;
    TableOptions opts;
    TableState st;
    int regionAt;           // the table's region in regions; a cell's is the next
    Rect outer;             // h: a scrolled table's height, else 0 until it ends
    int an = -1;            // its accessibility node
    List<str> labels = List<str>();
    List<ColumnOptions> setup = List<ColumnOptions>();
    List<f32> x = List<f32>();
    List<f32> w = List<f32>();
    List<f32> contentW = List<f32>();
    f32 innerW = 0.0;       // the columns' width: the table's, less a scrollbar
    bool laidOut = false;
    int hoverBorder = -1;   // the column whose right border the mouse is on, or drags
    bool borderHeld = false;
    int row = -1;           // rows begun, less one
    bool rowOpen = false;
    bool cellOpen = false;
    int col = -1;           // the row's last cell begun
    f32 rowY = 0.0;
    f32 rowH = 0.0;
    f32 rowMin = 0.0;
    bool rowHeader = false;
    bool onlyHeaders = true;     // no row but header rows yet
    int bodyRows = 0;            // rows other than headers so far, for alternating backgrounds
    bool bgSet = false;
    Rgba8 bg = rgba(0, 0, 0, 0);
    int bgLayer = -1;            // the row's background quad (DrawList.placeholder)
    int bgAt = -1;
    int rowAn = -1;
    bool frozen = true;          // laying out the rows at the top that don't scroll
    f32 frozenBottom = 0.0;
}

// ClipperFrame is a list clipper between beginClipper and endClipper.
struct ClipperFrame {
    u32 key;
    int count;
    int first;
    int last;
    f32 pitch;          // an item's height and the spacing after it
    int table;          // the table it is in (index in tableStack), or -1
    f32 y;              // where the first item in view went
    bool measure;       // no height was given: measure the items shown
}

impl State {
    // ---------------------------------------------------------------- tables

    // curTable is the table being laid out in the current region (its own
    // or one of its cells'), as an index in tableStack, or -1.
    fn curTable(view self) : int {
        let n = self.tableStack.len() - 1;
        if n < 0 { return -1; }
        let d = self.regions.len() - 1 - self.tableStack[n].regionAt;
        d == 0 || d == 1 ? n : -1
    }

    fn needTable(view self, view str what) : int {
        let k = self.curTable();
        if k < 0 { panic("ui: {what} outside a beginTableWith table"); }
        k
    }

    // beginTableWith starts a table of columns columns. It reports whether
    // it shows (a scrolled table outside the view does not): then its
    // setup and rows follow, up to endTable.
    fn beginTableWith(ref self, view str label, int columns, TableOptions opts) : bool {
        if columns < 1 || columns > 512 { panic("ui: a table has 1 to 512 columns"); }
        let id = self.id(label);
        let t = self.theme;
        let n = self.regions.len() - 1;
        if self.regions[n].cols > 0 { panic("ui: beginTableWith inside columns or a beginTable table"); }
        var st = self.tables.get(id) ?? TableState {};
        if st.columns != columns { st = TableState { columns: columns }; }
        // where the table goes: place it to see, and put the region back,
        // so that endTable places it again with its height
        let saved = self.regions[n];
        let at = ref self.place(opts.width, 0.0);
        self.regions[n] = saved;
        let parent = saved;
        var h = 0.0;
        if opts.scrollY {
            h = opts.height > 0.0 ? opts.height : max(parent.clip.bottom() - t.windowPad - at.y, 3.0 * self.frameH());
        }
        let outer = Rect.new(at.x, at.y, at.w, h);
        if opts.scrollY && !self.visible(outer) {
            ref self.place(opts.width, h);
            return false;
        }
        let clip = opts.scrollY ? parent.clip.intersect(outer) : parent.clip.intersect(Rect.new(outer.x, parent.clip.y, outer.w, parent.clip.h));
        ref self.ids.push(id);
        let an = ref self.accessItem(id, window.AccessRole.Table, shown(label), outer);
        ref self.accessOpen(an);
        ref self.pushClip(clip);
        ref self.regions.push(Region {
            id: id, layer: parent.layer, clip: clip, left: outer.x, right: outer.right(), top: outer.y, cursorY: outer.y, maxY: outer.y,
        });
        ref self.tableStack.push(TableFrame {
            id: id, columns: columns, opts: opts, st: st, regionAt: self.regions.len() - 1, outer: outer, an: an,
            rowY: outer.y, frozen: opts.scrollY, frozenBottom: outer.y,
        });
        true
    }

    // tableSetupColumn names the next column and sets how it is sized and
    // sorted, before the first row.
    fn tableSetupColumn(ref self, view str label, ColumnOptions opts) {
        let k = self.needTable("tableSetupColumn");
        if self.tableStack[k].laidOut { panic("ui: tableSetupColumn after the table's first row or tableSortSpecs"); }
        if self.tableStack[k].setup.len() >= self.tableStack[k].columns { panic("ui: tableSetupColumn for more columns than the table has"); }
        ref self.tableStack[k].labels.push(label);
        ref self.tableStack[k].setup.push(opts);
    }

    fn tableMinColumnW(view self) : f32 { 2.0 * self.theme.cellPadX + max(self.theme.padX, 1.0) }

    // tableLayout works out the columns' widths and handles their borders
    // being dragged, once a frame, before the first row.
    fn tableLayout(ref self, int k) {
        if self.tableStack[k].laidOut { return; }
        self.tableStack[k].laidOut = true;
        let t = self.theme;
        let cols = self.tableStack[k].columns;
        while self.tableStack[k].setup.len() < cols {
            ref self.tableStack[k].labels.push("");
            ref self.tableStack[k].setup.push(ColumnOptions {});
        }
        let setup = self.tableStack[k].setup;
        let opts = self.tableStack[k].opts;
        let id = self.tableStack[k].id;
        let outer = self.tableStack[k].outer;
        var st = self.tableStack[k].st;
        if st.width.len() != cols {
            ref st.width.clear();
            ref st.weight.clear();
            ref st.contentW.clear();
            for c in 0..cols {
                ref st.width.push(setup[c].width > 0.0 ? setup[c].width : -1.0);
                ref st.weight.push(setup[c].weight > 0.0 ? setup[c].weight : 1.0);
                ref st.contentW.push(0.0);
            }
        }
        // the sort a sortable table starts with: its columns marked
        // defaultSort, else (unless a column may be unsorted) the first
        if opts.sortable && !st.sortInit {
            st.sortInit = true;
            st.sortDirty = true;
            for c in 0..cols {
                if setup[c].defaultSort && !setup[c].noSort && (opts.sortMulti || st.sort.len() == 0) {
                    ref st.sort.push(ColumnSort { column: c, descending: setup[c].preferDescending });
                }
            }
            if st.sort.len() == 0 && !opts.sortTristate {
                var c = 0;
                while c < cols && setup[c].noSort { c += 1; }
                if c < cols { ref st.sort.push(ColumnSort { column: c, descending: setup[c].preferDescending }); }
            }
        }
        let bar = opts.scrollY && st.contentH > outer.h - st.frozenH + 0.5 ? t.scrollbar : 0.0;
        let innerW = max(outer.w - bar, 0.0);
        let minW = self.tableMinColumnW();
        var (xs, ws) = columnWidths(st, outer.x, innerW, minW);
        // the borders between columns, dragged to resize them
        var hoverBorder = -1;
        var held = false;
        if opts.resizable {
            let s = self.scale;
            let hitH = max(st.height, self.lineH() + 2.0 * t.cellPadY);
            for c in 0..cols {
                let last = c == cols - 1;
                let stretched = st.width[c] < 0.0;
                if setup[c].noResize || (last && stretched) { continue; }
                if !last && stretched && setup[c + 1].noResize { continue; }
                let bx = xs[c] + ws[c];
                let hit = Rect.new(bx - (4.0 * s).floor(), outer.y, (8.0 * s).floor(), hitH);
                let i = ref self.behave(hashStr(id, "#border{c}"), hit);
                if i.hovered || i.held {
                    self.cursorWant = window.Cursor.ResizeEW;
                    hoverBorder = c;
                    held = i.held;
                }
                if i.pressed { self.dragOffset = vec2(self.mouse.x - bx, 0.0); }
                if i.pressed && self.doubleClicked && !stretched {
                    // fit a fixed column to what its items wanted (a click without a drag)
                    st.width[c] = max(st.contentW[c] + 2.0 * t.cellPadX, minW);
                    self.active = 0;
                } else if i.held {
                    let want = self.mouse.x - self.dragOffset.x - xs[c];
                    if !stretched {
                        st.width[c] = max(want.floor(), minW);
                    } else {
                        // a stretched column gives to, or takes from, the next
                        let total = ws[c] + ws[c + 1];
                        let nw = want.clampTo(minW, max(total - minW, minW)).floor();
                        if st.width[c + 1] < 0.0 {
                            let sw = st.weight[c] + st.weight[c + 1];
                            st.weight[c] = sw * nw / total;
                            st.weight[c + 1] = sw - st.weight[c];
                        } else {
                            st.width[c + 1] = max(total - nw, minW);
                        }
                    }
                }
            }
            let (xs2, ws2) = columnWidths(st, outer.x, innerW, minW);
            xs = xs2;
            ws = ws2;
        }
        self.tableStack[k].st = st;
        self.tableStack[k].x = xs;
        self.tableStack[k].w = ws;
        self.tableStack[k].innerW = innerW;
        self.tableStack[k].hoverBorder = hoverBorder;
        self.tableStack[k].borderHeld = held;
        var List<f32> cw = List<f32>();
        for c in 0..cols { ref cw.push(0.0); }
        self.tableStack[k].contentW = cw;
    }

    // tableNextRow starts a row at least minH pixels tall.
    fn tableNextRow(ref self, f32 minH = 0.0) {
        let k = self.needTable("tableNextRow");
        ref self.tableRow(k, minH, false);
    }

    fn tableRow(ref self, int k, f32 minH, bool header) {
        ref self.tableLayout(k);
        ref self.tableEndRow(k);
        let row = self.tableStack[k].row + 1;
        // a scrolled table's rows at the top stay put: header rows before
        // any other, and the first freezeRows
        let frozen = row < self.tableStack[k].opts.freezeRows || (header && self.tableStack[k].onlyHeaders);
        if self.tableStack[k].frozen && !frozen { ref self.tableStartBody(k); }
        if !header { self.tableStack[k].onlyHeaders = false; }
        self.tableStack[k].row = row;
        self.tableStack[k].rowOpen = true;
        self.tableStack[k].cellOpen = false;
        self.tableStack[k].col = -1;
        self.tableStack[k].rowHeader = header;
        self.tableStack[k].rowMin = minH;
        self.tableStack[k].rowH = 0.0;
        self.tableStack[k].bgSet = false;
        // the background goes under the cells; it is placed when the row ends
        let l = self.layer();
        self.tableStack[k].bgLayer = l;
        self.tableStack[k].bgAt = l < 0 ? ref self.root.placeholder() : ref self.windows[l].list.placeholder();
        let id = self.tableStack[k].id;
        let outer = self.tableStack[k].outer;
        let an = ref self.accessItem(hashStr(id, "#row{row}"), window.AccessRole.Row, "", Rect.new(outer.x, self.tableStack[k].rowY, outer.w, 0.0));
        self.tableStack[k].rowAn = an;
        ref self.accessOpen(an);
    }

    // tableStartBody ends a scrolled table's rows at the top: what follows
    // scrolls, clipped below them.
    fn tableStartBody(ref self, int k) {
        if !self.tableStack[k].frozen { return; }
        self.tableStack[k].frozen = false;
        let y = self.tableStack[k].rowY;
        let outer = self.tableStack[k].outer;
        self.tableStack[k].frozenBottom = y;
        self.tableStack[k].rowY = y - self.tableStack[k].st.scroll;
        let at = self.tableStack[k].regionAt;
        let body = self.regions[at].clip.intersect(Rect.new(outer.x, y, outer.w, max(outer.bottom() - y, 0.0)));
        self.regions[at].clip = body;
        ref self.popClip();
        ref self.pushClip(body);
    }

    // tableEndRow finishes the row being laid out: its height, background
    // and border, and moves down past it.
    fn tableEndRow(ref self, int k) {
        if !self.tableStack[k].rowOpen { return; }
        ref self.tableEndCell(k);
        let t = self.theme;
        let outer = self.tableStack[k].outer;
        let opts = self.tableStack[k].opts;
        let header = self.tableStack[k].rowHeader;
        let y = self.tableStack[k].rowY;
        var h = max(self.tableStack[k].rowH, self.tableStack[k].rowMin);
        if h <= 0.0 { h = self.lineH() + 2.0 * t.cellPadY; }
        let r = Rect.new(outer.x, y, self.tableStack[k].innerW, h);
        let odd = self.tableStack[k].bodyRows % 2 == 1;
        var bg = rgba(0, 0, 0, 0);
        if self.tableStack[k].bgSet {
            bg = self.tableStack[k].bg;
        } else if header {
            bg = t.tableHeaderBg;
        } else if opts.rowBg {
            bg = odd ? t.tableRowAlt : t.tableRowBg;
        }
        let l = self.tableStack[k].bgLayer;
        let at = self.tableStack[k].bgAt;
        if l < 0 { ref self.root.setQuad(at, r, bg); } else { ref self.windows[l].list.setQuad(at, r, bg); }
        if !header { self.tableStack[k].bodyRows += 1; }
        if opts.borders || opts.bordersInnerH {
            ref self.drawRect(Rect.new(r.x, r.bottom() - t.border, r.w, t.border), header ? t.tableBorder : t.tableBorderLight);
        }
        let an = self.tableStack[k].rowAn;
        if an >= 0 { self.anodes[an].height = h; }
        ref self.accessClose();
        self.tableStack[k].rowY = y + h;
        self.tableStack[k].rowOpen = false;
    }

    // tableNextColumn moves to the row's next cell, starting a row when
    // the last one is full (or none is begun). Items go in the cell until
    // the next. It reports whether the cell's column shows.
    fn tableNextColumn(ref self) : bool {
        let k = self.needTable("tableNextColumn");
        ref self.tableLayout(k);
        var c = self.tableStack[k].rowOpen ? self.tableStack[k].col + 1 : 0;
        if c >= self.tableStack[k].columns || !self.tableStack[k].rowOpen {
            ref self.tableRow(k, 0.0, false);
            c = 0;
        }
        ref self.tableBeginCell(k, c);
        self.tableStack[k].w[c] > 0.0
    }

    // tableSetColumnIndex moves to cell c of the current row (starting one
    // if none is begun).
    fn tableSetColumnIndex(ref self, int c) : bool {
        let k = self.needTable("tableSetColumnIndex");
        if c < 0 || c >= self.tableStack[k].columns { panic("ui: tableSetColumnIndex({c}) in a table of {self.tableStack[k].columns} columns"); }
        ref self.tableLayout(k);
        if !self.tableStack[k].rowOpen { ref self.tableRow(k, 0.0, false); }
        ref self.tableBeginCell(k, c);
        self.tableStack[k].w[c] > 0.0
    }

    fn tableBeginCell(ref self, int k, int c) {
        ref self.tableEndCell(k);
        let t = self.theme;
        let x = self.tableStack[k].x[c];
        let w = self.tableStack[k].w[c];
        let y = self.tableStack[k].rowY;
        let at = self.tableStack[k].regionAt;
        let tc = self.regions[at].clip;
        let clip = tc.intersect(Rect.new(x, tc.y, w, tc.h));
        ref self.pushClip(clip);
        let left = x + t.cellPadX;
        let top = y + t.cellPadY;
        ref self.regions.push(Region {
            id: hashStr(self.tableStack[k].id, "#col{c}"), layer: self.regions[at].layer, clip: clip,
            left: left, right: max(x + w - t.cellPadX, left), top: top, cursorY: top, maxY: top, maxX: left,
            padBottom: t.cellPadY,
        });
        self.tableStack[k].col = c;
        self.tableStack[k].cellOpen = true;
    }

    fn tableEndCell(ref self, int k) {
        if !self.tableStack[k].cellOpen { return; }
        if self.regions.len() - 1 != self.tableStack[k].regionAt + 1 {
            panic("ui: a table's cell left with a region begun in it not ended (beginScroll, beginChild, columns)");
        }
        let reg = self.region();
        ref self.regions.pop();
        ref self.popClip();
        let c = self.tableStack[k].col;
        let used = reg.maxY + self.theme.cellPadY - self.tableStack[k].rowY;
        self.tableStack[k].rowH = max(self.tableStack[k].rowH, used);
        self.tableStack[k].contentW[c] = max(self.tableStack[k].contentW[c], reg.maxX - reg.left);
        self.tableStack[k].cellOpen = false;
    }

    // widenCellClip lets an item in a cell (a selectable spanning the row)
    // be hovered and drawn across the whole row: the cell's region and
    // drawing take the table's clip until restoreCellClip. It returns the
    // cell's clip, or null outside a beginTableWith cell.
    fn widenCellClip(ref self) : Rect? {
        let k = self.curTable();
        let n = self.regions.len() - 1;
        if k < 0 || !self.tableStack[k].cellOpen || n != self.tableStack[k].regionAt + 1 { return null; }
        let cell = self.regions[n].clip;
        let wide = self.regions[n - 1].clip;
        self.regions[n].clip = wide;
        let l = self.layer();
        if l < 0 { ref self.root.setClip(wide); } else { ref self.windows[l].list.setClip(wide); }
        cell
    }

    fn restoreCellClip(ref self, Rect cell) {
        let n = self.regions.len() - 1;
        self.regions[n].clip = cell;
        ref self.popClip();
    }

    // tableSetBgColor colours the current row's background.
    fn tableSetBgColor(ref self, Rgba8 c) {
        let k = self.needTable("tableSetBgColor");
        if !self.tableStack[k].rowOpen { panic("ui: tableSetBgColor outside a row"); }
        self.tableStack[k].bg = c;
        self.tableStack[k].bgSet = true;
    }

    // tableHeadersRow is a row of the columns' headers (tableSetupColumn's labels).
    fn tableHeadersRow(ref self) {
        let k = self.needTable("tableHeadersRow");
        ref self.tableRow(k, 0.0, true);
        for c in 0..self.tableStack[k].columns {
            ref self.tableBeginCell(k, c);
            let label = self.tableStack[k].labels[c];
            ref self.tableHeader(label);
        }
    }

    // tableHeader is a column's header in the current cell: hovered and
    // pressed as a button, sorting by the column when clicked (in a
    // sortable table), with an arrow for the way it sorts.
    fn tableHeader(ref self, view str label) {
        let k = self.needTable("tableHeader");
        if !self.tableStack[k].cellOpen { panic("ui: tableHeader outside a cell (tableNextColumn first)"); }
        let t = self.theme;
        let c = self.tableStack[k].col;
        let id = hashStr(self.tableStack[k].id, "#header{c}");
        let text = shown(label);
        let opts = self.tableStack[k].opts;
        let sortable = opts.sortable && !self.tableStack[k].setup[c].noSort;
        let tw = ref self.textW(text);
        let arrowW = sortable ? (self.lineH() * 0.65).floor() : 0.0;
        var order = -1;
        var desc = false;
        for i, s in self.tableStack[k].st.sort {
            if s.column == c {
                order = i;
                desc = s.descending;
            }
        }
        let many = self.tableStack[k].st.sort.len() > 1;
        let num = order >= 0 && many ? "{order + 1}" : "";
        let numW = num.isEmpty() ? 0.0 : ref self.textW(num);
        let r = ref self.placeSpan(tw + (arrowW > 0.0 ? t.spacingX + numW + arrowW : 0.0), self.lineH());
        let x = self.tableStack[k].x[c];
        let w = self.tableStack[k].w[c];
        let y = self.tableStack[k].rowY;
        let cell = Rect.new(x, y, w, r.bottom() + t.cellPadY - y);
        let i = ref self.behave(id, cell);
        self.lastItem = r;
        if i.clicked && sortable { ref self.tableSortClick(k, c, self.shift); }
        let an = ref self.accessItem(id, window.AccessRole.ColumnHeader, text, cell);
        if an >= 0 {
            self.anodes[an].value = order < 0 ? "" : (desc ? "descending" : "ascending");
            if sortable { self.anodes[an].actions = [window.AccessAction.Press]; }
        }
        if !self.visible(cell) { return; }
        if i.hovered || i.held {
            ref self.drawRect(cell, i.held && i.hovered ? t.headerActive : t.tableHeaderHover);
        }
        ref self.drawText(r.x, r.y, text, t.text);
        if order >= 0 {
            // the arrow at the cell's right, the sort's place before it when there are more
            let s = (arrowW * 0.5).floor();
            let ax = x + w - t.cellPadX - arrowW;
            let cy = r.y + (self.lineH() * 0.5).floor();
            let cx = ax + s;
            if desc {
                ref self.drawTriangle(vec2(cx - s, cy - s * 0.5), vec2(cx + s, cy - s * 0.5), vec2(cx, cy + s * 0.5), t.text);
            } else {
                ref self.drawTriangle(vec2(cx, cy - s * 0.5), vec2(cx + s, cy + s * 0.5), vec2(cx - s, cy + s * 0.5), t.text);
            }
            if !num.isEmpty() { ref self.drawText(ax - numW, r.y, num, t.textDim); }
        }
    }

    // tableSortClick applies a click on column c's header: it sorts by c
    // alone (Shift, with sortMulti: adds c to the sort), and a column
    // already sorted by turns round (with sortTristate, after both ways,
    // leaves the sort).
    fn tableSortClick(ref self, int k, int c, bool shift) {
        let opts = self.tableStack[k].opts;
        let prefer = self.tableStack[k].setup[c].preferDescending;
        var sort = self.tableStack[k].st.sort;
        let at = sort.findIndex(s => s.column == c);
        var keep = true;
        var desc = prefer;
        if at != null {
            let was = sort[at].descending;
            if opts.sortTristate && was != prefer {
                keep = false;
            } else {
                desc = !was;
            }
        }
        if shift && opts.sortMulti {
            if at != null && keep {
                sort[at].descending = desc;
            } else if at != null {
                ref sort.remove(at);
            } else {
                ref sort.push(ColumnSort { column: c, descending: desc });
            }
        } else {
            ref sort.clear();
            if keep { ref sort.push(ColumnSort { column: c, descending: desc }); }
        }
        self.tableStack[k].st.sort = sort;
        self.tableStack[k].st.sortDirty = true;
    }

    // tableSortSpecs is how the table being laid out is sorted, or null if
    // it isn't sortable; dirty says whether that changed since the last
    // call (or this is the first), and is then cleared.
    fn tableSortSpecs(ref self) : TableSortSpecs? {
        let k = self.needTable("tableSortSpecs");
        if !self.tableStack[k].opts.sortable { return null; }
        ref self.tableLayout(k);
        let specs = TableSortSpecs { specs: self.tableStack[k].st.sort, dirty: self.tableStack[k].st.sortDirty };
        self.tableStack[k].st.sortDirty = false;
        specs
    }

    // endTableWith ends the table being laid out: borders, its scrollbar,
    // and its place in the layout.
    fn endTableWith(ref self) {
        let k = self.tableStack.len() - 1;
        ref self.tableLayout(k);
        ref self.tableEndRow(k);
        if self.regions.len() - 1 != self.tableStack[k].regionAt {
            panic("ui: endTable with a region begun in a cell not ended");
        }
        ref self.tableStartBody(k);
        let t = self.theme;
        let id = self.tableStack[k].id;
        let opts = self.tableStack[k].opts;
        let outer = self.tableStack[k].outer;
        let cols = self.tableStack[k].columns;
        let rowY = self.tableStack[k].rowY;
        let frozenBottom = self.tableStack[k].frozenBottom;
        var st = self.tableStack[k].st;
        ref self.regions.pop();
        ref self.popClip();
        let h = opts.scrollY ? outer.h : rowY - outer.y;
        let box = Rect.new(outer.x, outer.y, outer.w, h);
        // the borders: between columns (the one under the mouse, or dragged, lit), and round it
        let hb = self.tableStack[k].hoverBorder;
        let inner = opts.borders || opts.bordersInnerV;
        let clip = self.region().clip.intersect(box);
        ref self.pushClip(clip);
        for c in 0..cols {
            let bx = self.tableStack[k].x[c] + self.tableStack[k].w[c];
            if c == hb {
                ref self.drawRect(Rect.new(bx - t.border, box.y, t.border, h), self.tableStack[k].borderHeld ? t.buttonActive : t.buttonHover);
            } else if inner && c < cols - 1 {
                ref self.drawRect(Rect.new(bx - t.border, box.y, t.border, h), t.tableBorderLight);
            }
        }
        if opts.borders || opts.bordersOuter { ref self.drawBorder(box, t.tableBorder, t.border); }
        ref self.popClip();
        // the scrolled rows' scrollbar, below the rows at the top
        if opts.scrollY {
            let contentH = rowY - frozenBottom + st.scroll;
            let reg = self.region();
            let layerId = reg.layer < 0 ? 0 : self.windows[reg.layer].id;
            let over = layerId == self.hoveredWin && reg.clip.contains(self.mouse);
            let area = Rect.new(outer.x, frozenBottom, outer.w, max(outer.bottom() - frozenBottom, 0.0));
            st.scroll = ref self.scrollbar(hashStr(id, "#scroll"), area, contentH, st.scroll, over, 0.0);
            st.contentH = contentH;
            st.frozenH = frozenBottom - outer.y;
        }
        st.height = h;
        st.contentW = self.tableStack[k].contentW;
        ref self.tables.set(id, st);
        let an = self.tableStack[k].an;
        if an >= 0 { self.anodes[an].height = h; }
        ref self.tableStack.pop();
        ref self.accessClose();
        ref self.ids.pop();
        // its place in the layout, now that its height is known
        let r = ref self.place(opts.width, h);
        self.lastId = id;
        self.lastItem = r;
    }

    // ---------------------------------------------------------------- list clippers

    // beginClipper stands in for the items of a list of count that are out
    // of view in the current region (or table), each itemH pixels tall
    // (0: as tall as the items shown last frame measured, a framed line at
    // first), and returns the
    // range of those in view, first to last (exclusive), to be laid out
    // before endClipper.
    fn beginClipper(ref self, int count, f32 itemH) : (int, int) {
        let t = self.theme;
        let key = self.id("##clipper");
        let k = self.curTable();
        var pitch = 0.0;
        var y = 0.0;
        var clip = Rect.new(0.0, 0.0, 0.0, 0.0);
        if k >= 0 {
            ref self.tableLayout(k);
            ref self.tableEndRow(k);
            if self.tableStack[k].row + 1 >= self.tableStack[k].opts.freezeRows { ref self.tableStartBody(k); }
            pitch = itemH > 0.0 ? itemH : (self.clipPitch.get(key) ?? self.frameH() + 2.0 * t.cellPadY);
            y = self.tableStack[k].rowY;
            clip = self.regions[self.tableStack[k].regionAt].clip;
        } else {
            let r = self.region();
            if r.cols > 0 { panic("ui: beginClipper in columns or a beginTable table"); }
            pitch = itemH > 0.0 ? itemH + t.spacingY : (self.clipPitch.get(key) ?? self.frameH() + t.spacingY);
            y = r.cursorY;
            clip = r.clip;
        }
        pitch = max(pitch, 1.0);
        let n = max(count, 0);
        let first = int(((clip.y - y) / pitch).floor()).clampTo(0, n);
        let last = int(((clip.bottom() - y) / pitch).ceil()).clampTo(first, n);
        ref self.clipSkip(k, first, pitch);
        let y1 = k >= 0 ? self.tableStack[k].rowY : self.region().cursorY;
        ref self.clippers.push(ClipperFrame { key: key, count: n, first: first, last: last, pitch: pitch, table: k, y: y1, measure: itemH <= 0.0 });
        (first, last)
    }

    // clipSkip moves past n items of pitch pixels without laying them out.
    fn clipSkip(ref self, int k, int n, f32 pitch) {
        if n <= 0 { return; }
        let d = f32(n) * pitch;
        if k >= 0 {
            self.tableStack[k].rowY += d;
            self.tableStack[k].row += n;
            self.tableStack[k].bodyRows += n;
            self.tableStack[k].onlyHeaders = false;
            return;
        }
        let i = self.regions.len() - 1;
        self.regions[i].cursorY += d;
        self.regions[i].maxY = max(self.regions[i].maxY, self.regions[i].cursorY - self.theme.spacingY);
        self.regions[i].sameLine = false;
        self.regions[i].lineH = 0.0;
    }

    fn endClipper(ref self) {
        let n = self.clippers.len() - 1;
        if n < 0 { panic("ui: endClipper without beginClipper"); }
        let c = self.clippers[n];
        ref self.clippers.pop();
        let k = c.table;
        if k >= 0 {
            if self.curTable() != k { panic("ui: endClipper outside the table its beginClipper was in"); }
            ref self.tableEndRow(k);
        }
        let y = k >= 0 ? self.tableStack[k].rowY : self.region().cursorY;
        if c.measure && c.last > c.first {
            let shown = c.last - c.first;
            ref self.clipPitch.set(c.key, (y - c.y) / f32(shown));
        }
        ref self.clipSkip(k, c.count - c.last, c.pitch);
    }
}

// columnWidths places a table's columns from x0 across innerW pixels:
// fixed ones at their widths, stretched ones sharing the rest by weight.
priv fn columnWidths(view TableState st, f32 x0, f32 innerW, f32 minW) : (List<f32>, List<f32>) {
    let cols = st.width.len();
    var List<f32> ws = List<f32>();
    var fixed = 0.0;
    var weights = 0.0;
    var lastStretched = -1;
    for c in 0..cols {
        if st.width[c] >= 0.0 {
            let w = max(st.width[c], minW);
            ref ws.push(w);
            fixed += w;
        } else {
            ref ws.push(0.0);
            weights += st.weight[c];
            lastStretched = c;
        }
    }
    let share = max(innerW - fixed, 0.0);
    var given = 0.0;
    for c in 0..cols {
        if st.width[c] < 0.0 {
            var w = weights > 0.0 ? (share * st.weight[c] / weights).floor() : 0.0;
            if c == lastStretched { w = share - given; }
            w = max(w, minW);
            ws[c] = w;
            given += w;
        }
    }
    var List<f32> xs = List<f32>();
    var x = x0;
    for c in 0..cols {
        ref xs.push(x);
        x += ws[c];
    }
    (xs, ws)
}
