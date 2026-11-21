// The scanner turns the text into tokens, as libyaml's and PyYAML's do:
// indentation becomes BLOCK-*-START and BLOCK-END tokens, and a KEY token
// is put back in front of a "simple key" once the ':' after it is seen.
// It follows YAML 1.2 where 1.1 differs: ':' and '#' inside plain
// scalars, anchors of any non-space characters, line breaks only CR and LF.

const T_STREAM_START = 1;
const T_STREAM_END = 2;
const T_VERSION = 3;          // %YAML: value is the version
const T_TAG_DIRECTIVE = 4;    // %TAG: value handle, suffix prefix
const T_DOC_START = 5;
const T_DOC_END = 6;
const T_BLOCK_SEQ_START = 7;
const T_BLOCK_MAP_START = 8;
const T_BLOCK_END = 9;
const T_FLOW_SEQ_START = 10;
const T_FLOW_SEQ_END = 11;
const T_FLOW_MAP_START = 12;
const T_FLOW_MAP_END = 13;
const T_BLOCK_ENTRY = 14;
const T_FLOW_ENTRY = 15;
const T_KEY = 16;
const T_VALUE = 17;
const T_ALIAS = 18;
const T_ANCHOR = 19;
const T_TAG = 20;             // value handle ("" for verbatim), suffix
const T_SCALAR = 21;          // value, style

fn tokenName(int k) : str {
    match k {
        1 => "<stream start>",
        2 => "<stream end>",
        3 => "%YAML",
        4 => "%TAG",
        5 => "'---'",
        6 => "'...'",
        7 => "<block sequence start>",
        8 => "<block mapping start>",
        9 => "<block end>",
        10 => "'['",
        11 => "']'",
        12 => "'\{'",
        13 => "'\}'",
        14 => "'-'",
        15 => "','",
        16 => "'?'",
        17 => "':'",
        18 => "an alias",
        19 => "an anchor",
        20 => "a tag",
        21 => "a scalar",
        _ => "?",
    }
}

struct Tok {
    int kind;
    str value = "";
    str suffix = "";
    ScalarStyle style = ScalarStyle.Plain;
    int line = 0;
    int col = 0;
}

struct SimpleKey {
    bool possible = false;
    bool tabSep = false;
    bool required = false;
    int tokenNumber = 0;
    int index = 0;
    int line = 0;
    int col = 0;
}

struct Scanner {
    priv str text;
    priv *u8 p;
    priv int n;
    priv int i;
    priv int line;               // 1-based
    priv int col;                // 0-based, in characters
    priv List<Tok> tokens;
    priv int head;               // tokens before head have been taken
    priv int taken;              // how many tokens have been taken in all
    priv bool done;              // STREAM-END is queued
    priv bool started;
    priv int flowLevel;
    priv int indent;
    priv List<int> indents;
    priv bool allowSimpleKey;
    priv List<SimpleKey> keys;   // the possible simple key at each flow level
    priv bool adjacentValue;     // a ':' right after a quoted scalar or flow end is a value (1.2)
    priv bool tabIndent;         // the current line's indentation has a tab in it
    priv bool tabSep;            // the space before the current token has a tab in it
    priv List<int> flowKinds;    // [ or { for each open flow collection
    priv int lineSpaces;         // spaces before the first tab or token of the current line
    priv bool lineStart;         // no token yet on the current line
    priv bool failed;
    priv int errLine;
    priv int errCol;
    priv str errMsg;
}

fn isBreakB(int c) : bool { c == 10 || c == 13 }
fn isBlankB(int c) : bool { c == 32 || c == 9 }
fn isFlowInd(int c) : bool { c == 44 || c == 91 || c == 93 || c == 123 || c == 125 }

impl Scanner {
    fn new(view str text0) : Scanner unsafe {
        // a last line of only spaces counts as ended by a line break
        var text = text0;
        let tp = core.strData(text0);
        var k = core.strLen(text0);
        while k > 0 && (tp[k - 1] == 32 || tp[k - 1] == 9) { k -= 1; }
        if k < core.strLen(text0) && (k == 0 || tp[k - 1] == 10 || tp[k - 1] == 13) { text = "{text0}\n"; }
        Scanner {
            text: text, p: core.strData(text), n: core.strLen(text), i: 0, line: 1, col: 0,
            tokens: List<Tok>(), head: 0, taken: 0, done: false, started: false, flowLevel: 0,
            indent: -1, indents: List<int>(), allowSimpleKey: true, keys: List<SimpleKey>(),
            adjacentValue: false, tabIndent: false, tabSep: false, flowKinds: List<int>(), lineSpaces: 0, lineStart: true, failed: false, errLine: 0, errCol: 0, errMsg: "",
        }
    }

    fn error(view self) : YamlError { YamlError.Syntax(self.errLine, self.errCol + 1, self.errMsg) }

    fn ok(view self) : bool { !self.failed }

    priv fn fail(ref self, str msg) {
        if self.failed { return; }
        self.failed = true;
        self.errLine = self.line;
        self.errCol = self.col;
        self.errMsg = msg;
    }

    priv fn failAt(ref self, int line, int col, str msg) {
        if self.failed { return; }
        self.failed = true;
        self.errLine = line;
        self.errCol = col;
        self.errMsg = msg;
    }

    // peek is the byte k ahead, or -1 at the end.
    priv fn peek(view self, int k) : int unsafe {
        let j = self.i + k;
        if j >= self.n { return -1; }
        int(self.p[j])
    }

    priv fn blankOrEnd(view self, int k) : bool {
        let c = self.peek(k);
        c < 0 || c == 32 || c == 9 || c == 10 || c == 13
    }

    // forward moves over n bytes of one line.
    priv fn forward(ref self, int n) unsafe {
        var k = 0;
        while k < n && self.i < self.n {
            if self.p[self.i] & 0xC0 != 0x80 { self.col += 1; }
            self.i += 1;
            k += 1;
        }
    }

    // lineBreak moves over a line break (CR, LF or CRLF) and gives "\n".
    priv fn lineBreak(ref self) : bool {
        let c = self.peek(0);
        if c == 13 && self.peek(1) == 10 {
            self.i += 2;
        } else if c == 13 || c == 10 {
            self.i += 1;
        } else {
            return false;
        }
        self.line += 1;
        self.col = 0;
        true
    }

    // ------------------------------------------------------------ the token queue

    // peekToken is the next token, fetching more as needed (null after an error).
    fn peekToken(ref self) : *Tok unsafe {
        while ref self.needMore() {
            ref self.fetchNext();
            if self.failed { return mem.null<Tok>(); }
        }
        if self.head >= self.tokens.len { return mem.null<Tok>(); }
        mem.offset(self.tokens.asSlice().data(), self.head)
    }

    // takeToken drops the token peekToken gave.
    fn takeToken(ref self) {
        self.head += 1;
        self.taken += 1;
        if self.head > 64 && self.head * 2 > self.tokens.len {
            var rest = List<Tok>();
            var k = self.head;
            while k < self.tokens.len {
                ref rest.push(self.tokens[k]);
                k += 1;
            }
            self.tokens = rest;
            self.head = 0;
        }
    }

    priv fn add(ref self, int kind, int line, int col) {
        ref self.tokens.push(Tok { kind: kind, line: line, col: col });
    }

    priv fn needMore(ref self) : bool {
        if self.failed { return false; }
        if self.done { return false; }
        if self.head >= self.tokens.len { return true; }
        ref self.staleKeys();
        let next = self.nextPossibleKey();
        next >= 0 && next == self.taken
    }

    priv fn nextPossibleKey(view self) : int {
        var m = -1;
        for k in self.keys.asSlice() {
            if k.possible && (m < 0 || k.tokenNumber < m) { m = k.tokenNumber; }
        }
        m
    }

    priv fn staleKeys(ref self) {
        var lvl = 0;
        while lvl < self.keys.len {
            let k = self.keys[lvl];
            if k.possible && lvl == 0 && (k.line != self.line || k.index + 1024 < self.i) {
                if k.required {
                    ref self.failAt(k.line, k.col, "could not find expected ':' after a simple key");
                    return;
                }
                self.keys[lvl].possible = false;
            }
            lvl += 1;
        }
    }

    priv fn ensureKeyLevel(ref self) {
        while self.keys.len <= self.flowLevel { ref self.keys.push(SimpleKey {}); }
    }

    priv fn saveSimpleKey(ref self) {
        let required = self.flowLevel == 0 && self.indent == self.col;
        if self.allowSimpleKey {
            ref self.removeSimpleKey();
            ref self.ensureKeyLevel();
            self.keys[self.flowLevel] = SimpleKey {
                possible: true, tabSep: self.tabSep, required: required, tokenNumber: self.taken + self.tokens.len - self.head,
                index: self.i, line: self.line, col: self.col,
            };
        }
    }

    priv fn removeSimpleKey(ref self) {
        ref self.ensureKeyLevel();
        let k = self.keys[self.flowLevel];
        if k.possible && k.required {
            ref self.failAt(k.line, k.col, "could not find expected ':' after a simple key");
        }
        self.keys[self.flowLevel].possible = false;
    }

    priv fn unwindIndent(ref self, int column) {
        if self.flowLevel > 0 { return; }
        while self.indent > column {
            ref self.add(T_BLOCK_END, self.line, self.col);
            self.indent = self.indents[self.indents.len - 1];
            ref self.indents.pop();
        }
    }

    priv fn addIndent(ref self, int column) : bool {
        if self.indent < column {
            ref self.indents.push(self.indent);
            self.indent = column;
            return true;
        }
        false
    }

    // ------------------------------------------------------------ fetching

    priv fn fetchNext(ref self) unsafe {
        if !self.started {
            self.started = true;
            // a byte order mark
            if self.peek(0) == 0xEF && self.peek(1) == 0xBB && self.peek(2) == 0xBF { self.i += 3; }
            ref self.add(T_STREAM_START, 1, 0);
            return;
        }
        ref self.skipToNext();
        if self.failed { return; }
        ref self.staleKeys();
        ref self.unwindIndent(self.col);
        let c = self.peek(0);
        let adjacent = self.adjacentValue;
        self.adjacentValue = false;
        if c < 0 {
            ref self.unwindIndent(-1);
            ref self.removeSimpleKey();
            self.allowSimpleKey = false;
            ref self.add(T_STREAM_END, self.line, self.col);
            self.done = true;
            return;
        }
        if c == 37 && self.col == 0 {
            ref self.unwindIndent(-1);
            ref self.removeSimpleKey();
            self.allowSimpleKey = false;
            ref self.scanDirective();
            return;
        }
        if self.col == 0 && (c == 45 || c == 46) && self.peek(1) == c && self.peek(2) == c && self.blankOrEnd(3) {
            ref self.unwindIndent(-1);
            ref self.removeSimpleKey();
            self.allowSimpleKey = false;
            let l = self.line;
            let co = self.col;
            ref self.forward(3);
            ref self.add(c == 45 ? T_DOC_START : T_DOC_END, l, co);
            if c == 46 {
                ref self.skipBlanks();
                if self.peek(0) >= 0 && self.peek(0) != 35 && !isBreakB(self.peek(0)) { ref self.fail("only a comment may follow '...' on its line"); }
            }
            return;
        }
        if c == 91 || c == 123 {
            ref self.saveSimpleKey();
            self.flowLevel += 1;
            ref self.flowKinds.push(c);
            ref self.ensureKeyLevel();
            self.allowSimpleKey = true;
            ref self.add(c == 91 ? T_FLOW_SEQ_START : T_FLOW_MAP_START, self.line, self.col);
            ref self.forward(1);
            return;
        }
        if c == 93 || c == 125 {
            ref self.removeSimpleKey();
            if self.flowLevel > 0 {
                self.keys[self.flowLevel].possible = false;
                self.flowLevel -= 1;
                ref self.flowKinds.pop();
            }
            self.allowSimpleKey = false;
            self.adjacentValue = true;
            ref self.add(c == 93 ? T_FLOW_SEQ_END : T_FLOW_MAP_END, self.line, self.col);
            ref self.forward(1);
            return;
        }
        if c == 44 {
            self.allowSimpleKey = true;
            ref self.removeSimpleKey();
            ref self.add(T_FLOW_ENTRY, self.line, self.col);
            ref self.forward(1);
            return;
        }
        // a tab may separate tokens, but not set the indentation of a new block collection
        let tabbed = self.tabSep && self.flowLevel == 0 && self.indent < self.col;
        self.lineStart = false;
        if c == 45 && self.blankOrEnd(1) {
            if tabbed {
                ref self.fail("tabs are not allowed for indentation");
                return;
            }
            if self.flowLevel == 0 {
                if !self.allowSimpleKey {
                    ref self.fail("block sequence entries are not allowed here");
                    return;
                }
                if ref self.addIndent(self.col) { ref self.add(T_BLOCK_SEQ_START, self.line, self.col); }
            }
            self.allowSimpleKey = true;
            ref self.removeSimpleKey();
            ref self.add(T_BLOCK_ENTRY, self.line, self.col);
            ref self.forward(1);
            return;
        }
        if c == 63 && (self.blankOrEnd(1) || (self.flowLevel > 0 && isFlowInd(self.peek(1)))) {
            if tabbed {
                ref self.fail("tabs are not allowed for indentation");
                return;
            }
            if self.flowLevel == 0 {
                if !self.allowSimpleKey {
                    ref self.fail("mapping keys are not allowed here");
                    return;
                }
                if ref self.addIndent(self.col) { ref self.add(T_BLOCK_MAP_START, self.line, self.col); }
            }
            self.allowSimpleKey = self.flowLevel == 0;
            ref self.removeSimpleKey();
            ref self.add(T_KEY, self.line, self.col);
            ref self.forward(1);
            return;
        }
        if c == 58 && (self.blankOrEnd(1) || (self.flowLevel > 0 && (isFlowInd(self.peek(1)) || adjacent))) {
            ref self.fetchValue();
            return;
        }
        if c == 42 || c == 38 {
            ref self.saveSimpleKey();
            self.allowSimpleKey = false;
            ref self.scanAnchor(c == 42);
            return;
        }
        if c == 33 {
            ref self.saveSimpleKey();
            self.allowSimpleKey = false;
            ref self.scanTag();
            return;
        }
        if (c == 124 || c == 62) && self.flowLevel == 0 {
            self.allowSimpleKey = true;
            ref self.removeSimpleKey();
            ref self.scanBlockScalar(c == 62);
            return;
        }
        if c == 39 || c == 34 {
            ref self.saveSimpleKey();
            self.allowSimpleKey = false;
            ref self.scanFlowScalar(c == 34);
            self.adjacentValue = true;
            return;
        }
        if ref self.checkPlain() {
            ref self.saveSimpleKey();
            self.allowSimpleKey = false;
            ref self.scanPlain();
            return;
        }
        if c >= 32 && c < 127 {
            ref self.fail("found character '{char(u32(c))}' that cannot start any token");
        } else {
            ref self.fail("found a character that cannot start any token");
        }
    }

    priv fn fetchValue(ref self) {
        ref self.ensureKeyLevel();
        let k = self.keys[self.flowLevel];
        if k.possible {
            if self.flowLevel > 0 && k.line != self.line && self.flowKinds.len > 0 && self.flowKinds[self.flowKinds.len - 1] == 91 {
                ref self.failAt(k.line, k.col, "an implicit key in a flow sequence must be on one line");
                return;
            }
            if k.tabSep && self.flowLevel == 0 && self.indent < k.col {
                ref self.failAt(k.line, k.col, "tabs are not allowed for indentation");
                return;
            }
            // the simple key gets its KEY token now
            let at = self.head + k.tokenNumber - self.taken;
            ref self.tokens.insert(at, Tok { kind: T_KEY, line: k.line, col: k.col });
            if self.flowLevel == 0 && ref self.addIndent(k.col) {
                ref self.tokens.insert(at, Tok { kind: T_BLOCK_MAP_START, line: k.line, col: k.col });
            }
            self.keys[self.flowLevel].possible = false;
            self.allowSimpleKey = false;
        } else {
            if self.flowLevel == 0 {
                if !self.allowSimpleKey {
                    ref self.fail("mapping values are not allowed here");
                    return;
                }
                if ref self.addIndent(self.col) { ref self.add(T_BLOCK_MAP_START, self.line, self.col); }
            }
            self.allowSimpleKey = self.flowLevel == 0;
            ref self.removeSimpleKey();
        }
        ref self.add(T_VALUE, self.line, self.col);
        ref self.forward(1);
    }

    // skipToNext passes spaces, tabs, comments and line breaks. It notes
    // a tab in a line's indentation, which can't start a block structure.
    priv fn skipToNext(ref self) {
        self.tabSep = false;
        loop {
            let before = self.i;
            loop {
                let c = self.peek(0);
                if c == 32 {
                    if self.lineStart && !self.tabIndent { self.lineSpaces += 1; }
                    ref self.forward(1);
                } else if c == 9 {
                    if self.lineStart { self.tabIndent = true; }
                    self.tabSep = true;
                    ref self.forward(1);
                } else {
                    break;
                }
            }
            if self.peek(0) == 35 {
                let pb = int(self.prevByte());
                if self.i == before && self.i > 0 && !self.lineStart && !isBreakB(pb) && !isBlankB(pb) {
                    ref self.fail("a comment must be separated from what comes before it by a space");
                    return;
                }
                while self.peek(0) >= 0 && !isBreakB(self.peek(0)) { ref self.forward(1); }
            }
            if ref self.lineBreak() {
                if self.flowLevel == 0 { self.allowSimpleKey = true; }
                self.lineStart = true;
                self.tabIndent = false;
                self.tabSep = false;
                self.lineSpaces = 0;
                continue;
            }
            break;
        }
        // flow content on a new line must be indented past the block it is in
        if self.flowLevel > 0 && self.lineStart && self.peek(0) >= 0 && self.lineSpaces <= self.indent && self.indent >= 0 {
            ref self.fail("a flow collection's lines must be indented more than the block they are in");
        }
    }

    priv fn prevByte(view self) : u8 unsafe { self.i > 0 ? self.p[self.i - 1] : u8(10) }

    priv fn checkPlain(view self) : bool {
        let c = self.peek(0);
        if c < 0 || c == 32 || c == 9 || isBreakB(c) { return false; }
        // indicators: - ? : , [ ] { } # & * ! | > ' " % @ `
        let ind = c == 45 || c == 63 || c == 58 || c == 44 || c == 91 || c == 93 || c == 123 || c == 125 || c == 35 ||
            c == 38 || c == 42 || c == 33 || c == 124 || c == 62 || c == 39 || c == 34 || c == 37 || c == 64 || c == 96;
        if !ind { return true; }
        if c == 45 || c == 63 || c == 58 {
            let d = self.peek(1);
            return !self.blankOrEnd(1) && !(self.flowLevel > 0 && isFlowInd(d));
        }
        false
    }

    // ------------------------------------------------------------ directives, anchors, tags

    priv fn scanDirective(ref self) {
        let l = self.line;
        let co = self.col;
        ref self.forward(1);
        var name = StrBuf.new();
        while self.peek(0) >= 0 && !self.blankOrEnd(0) {
            ref name.writeByte(u8.wrap(self.peek(0)));
            ref self.forward(1);
        }
        let nm = name.str();
        if nm.isEmpty() {
            ref self.fail("expected a directive name");
            return;
        }
        ref self.skipBlanks();
        if nm == "YAML" {
            var v = StrBuf.new();
            while self.peek(0) >= 0 && !self.blankOrEnd(0) {
                ref v.writeByte(u8.wrap(self.peek(0)));
                ref self.forward(1);
            }
            let vs = v.str();
            let dot = vs.find(".");
            if dot == null || dot == 0 || vs.sub(0, dot).parseInt().isErr() || vs.sub(dot + 1, vs.len()).parseInt().isErr() {
                ref self.fail("expected a version number in the %YAML directive, as 1.2");
                return;
            }
            ref self.tokens.push(Tok { kind: T_VERSION, value: vs, line: l, col: co });
        } else if nm == "TAG" {
            let handle = ref self.scanTagHandle();
            if self.failed { return; }
            if !isBlankB(self.peek(0)) {
                ref self.fail("expected a space after the %TAG handle");
                return;
            }
            ref self.skipBlanks();
            let prefix = ref self.scanUri(true);
            if self.failed { return; }
            if prefix.isEmpty() {
                ref self.fail("expected a tag prefix in the %TAG directive");
                return;
            }
            ref self.tokens.push(Tok { kind: T_TAG_DIRECTIVE, value: handle, suffix: prefix, line: l, col: co });
        } else {
            // a reserved directive: ignored
            while self.peek(0) >= 0 && !isBreakB(self.peek(0)) { ref self.forward(1); }
        }
        ref self.skipBlanks();
        if self.peek(0) == 35 {
            while self.peek(0) >= 0 && !isBreakB(self.peek(0)) { ref self.forward(1); }
        }
        if self.peek(0) >= 0 && !isBreakB(self.peek(0)) {
            ref self.fail("expected a comment or a line break after the directive");
        }
    }

    priv fn skipBlanks(ref self) {
        while isBlankB(self.peek(0)) { ref self.forward(1); }
    }

    // scanTagHandle reads "!", "!!" or "!word!".
    priv fn scanTagHandle(ref self) : str {
        if self.peek(0) != 33 {
            ref self.fail("expected a tag handle starting with '!'");
            return "";
        }
        var b = StrBuf.new();
        ref b.writeByte(33);
        ref self.forward(1);
        while isWordB(self.peek(0)) {
            ref b.writeByte(u8.wrap(self.peek(0)));
            ref self.forward(1);
        }
        if self.peek(0) == 33 {
            ref b.writeByte(33);
            ref self.forward(1);
        } else if b.len() > 1 {
            ref self.fail("expected '!' to end the tag handle");
        }
        ref b.take()
    }

    // scanUri reads URI characters, decoding %XX escapes.
    priv fn scanUri(ref self, bool allowFlow) : str {
        var b = StrBuf.new();
        loop {
            let c = self.peek(0);
            if c < 0 || c == 32 || c == 9 || isBreakB(c) { break; }
            if allowFlow && c == 62 { break; }
            if !allowFlow && (isFlowInd(c) || c == 33) { break; }
            if c == 37 {
                let h1 = hexDigit(self.peek(1));
                let h2 = hexDigit(self.peek(2));
                if h1 < 0 || h2 < 0 {
                    ref self.fail("expected a %XX escape in the tag");
                    return "";
                }
                ref b.writeByte(u8.wrap(h1 * 16 + h2));
                ref self.forward(3);
                continue;
            }
            ref b.writeByte(u8.wrap(c));
            ref self.forward(1);
        }
        ref b.take()
    }

    priv fn scanAnchor(ref self, bool alias) {
        let l = self.line;
        let co = self.col;
        ref self.forward(1);
        var b = StrBuf.new();
        loop {
            let c = self.peek(0);
            if c < 0 || c == 32 || c == 9 || isBreakB(c) || isFlowInd(c) { break; }
            ref b.writeByte(u8.wrap(c));
            ref self.forward(1);
        }
        if b.len() == 0 {
            ref self.fail(alias ? "expected an alias name after '*'" : "expected an anchor name after '&'");
            return;
        }
        ref self.tokens.push(Tok { kind: alias ? T_ALIAS : T_ANCHOR, value: ref b.take(), line: l, col: co });
    }

    priv fn scanTag(ref self) {
        let l = self.line;
        let co = self.col;
        var handle = "";
        var suffix = "";
        let c1 = self.peek(1);
        if c1 == 60 {
            // !<verbatim>
            ref self.forward(2);
            suffix = ref self.scanUri(true);
            if self.peek(0) != 62 {
                ref self.fail("expected '>' to end a verbatim tag");
                return;
            }
            ref self.forward(1);
            handle = "";
        } else if self.blankOrEnd(1) || (self.flowLevel > 0 && isFlowInd(c1)) {
            // "!": the non-specific tag
            ref self.forward(1);
            handle = "!";
            suffix = "";
        } else {
            // !suffix, !!suffix or !handle!suffix
            var k = 1;
            while isWordB(self.peek(k)) { k += 1; }
            if self.peek(k) == 33 {
                handle = ref self.scanTagHandle();
            } else {
                handle = "!";
                ref self.forward(1);
            }
            suffix = ref self.scanUri(false);
            if self.failed { return; }
            if suffix.isEmpty() && handle != "!" {
                ref self.fail("expected a tag suffix after {handle}");
                return;
            }
        }
        let c = self.peek(0);
        if !(c < 0 || c == 32 || c == 9 || isBreakB(c) || (self.flowLevel > 0 && c == 44)) {
            ref self.fail("expected a space after the tag");
            return;
        }
        ref self.tokens.push(Tok { kind: T_TAG, value: handle, suffix: suffix, line: l, col: co });
    }

    // ------------------------------------------------------------ scalars

    priv fn scanBlockScalar(ref self, bool folded) {
        let l = self.line;
        let co = self.col;
        ref self.forward(1);
        var chomp = 0;          // -1 strip, 0 clip, 1 keep
        var incr = 0;
        var k = 0;
        while k < 2 {
            let c = self.peek(0);
            if (c == 43 || c == 45) && chomp == 0 {
                chomp = c == 43 ? 1 : -1;
                ref self.forward(1);
            } else if c >= 49 && c <= 57 && incr == 0 {
                incr = c - 48;
                ref self.forward(1);
            } else if c == 48 {
                ref self.fail("the indentation indicator of a block scalar is 1 to 9");
                return;
            }
            k += 1;
        }
        let hdrEnd = self.i;
        ref self.skipBlanks();
        if self.peek(0) == 35 {
            if self.i == hdrEnd {
                ref self.fail("a comment must be separated from the block scalar header by a space");
                return;
            }
            while self.peek(0) >= 0 && !isBreakB(self.peek(0)) { ref self.forward(1); }
        }
        if self.peek(0) >= 0 && !isBreakB(self.peek(0)) {
            ref self.fail("expected a comment or a line break after the block scalar header");
            return;
        }
        ref self.lineBreak();
        let minIndent = self.indent + 1;
        var indent = 0;
        var breaks = StrBuf.new();
        if incr > 0 {
            indent = (self.indent >= 0 ? self.indent : -1) + incr;
            ref self.blockBreaks(indent, ref breaks);
        } else {
            // the first non-empty line sets the indentation; empty lines
            // before it may not be indented more
            var emptyMax = 0;
            loop {
                let c = self.peek(0);
                if c == 32 {
                    ref self.forward(1);
                } else if isBreakB(c) {
                    if self.col > emptyMax { emptyMax = self.col; }
                    ref self.lineBreak();
                    ref breaks.writeByte(10);
                } else {
                    break;
                }
            }
            if self.peek(0) < 0 && self.col > emptyMax { emptyMax = self.col; }
            var maxIndent = self.peek(0) < 0 ? emptyMax : self.col;
            if self.peek(0) == 9 && self.col < minIndent {
                ref self.fail("tabs are not allowed for indentation");
                return;
            }
            if self.peek(0) >= 0 && emptyMax > self.col {
                ref self.fail("an empty line at the start of a block scalar is indented more than its first line");
                return;
            }
            indent = maxIndent > minIndent ? maxIndent : minIndent;
            if indent < 1 && self.indent >= 0 { indent = 1; }
        }
        var out = StrBuf.new();
        var lineBreak = false;
        loop {
            if self.col != indent || self.peek(0) < 0 { break; }
            // a document marker ends the scalar
            if self.col == 0 && (self.peek(0) == 45 || self.peek(0) == 46) && self.peek(1) == self.peek(0) && self.peek(2) == self.peek(0) && self.blankOrEnd(3) { break; }
            ref out.write(breaks.str());
            ref breaks.clear();
            let leadingNonSpace = !isBlankB(self.peek(0));
            while self.peek(0) >= 0 && !isBreakB(self.peek(0)) {
                ref out.writeByte(u8.wrap(self.peek(0)));
                ref self.forward(1);
            }
            lineBreak = ref self.lineBreak();
            ref self.blockBreaks(indent, ref breaks);
            if self.col == indent && self.peek(0) >= 0 && !(self.col == 0 && (self.peek(0) == 45 || self.peek(0) == 46) && self.peek(1) == self.peek(0) && self.peek(2) == self.peek(0) && self.blankOrEnd(3)) {
                if folded && lineBreak && leadingNonSpace && !isBlankB(self.peek(0)) {
                    if breaks.len() == 0 { ref out.writeByte(32); }
                } else if lineBreak {
                    ref out.writeByte(10);
                }
            } else {
                break;
            }
        }
        if chomp >= 0 && lineBreak { ref out.writeByte(10); }
        if chomp == 1 { ref out.write(breaks.str()); }
        ref self.tokens.push(Tok { kind: T_SCALAR, value: ref out.take(), style: folded ? ScalarStyle.Folded : ScalarStyle.Literal, line: l, col: co });
    }

    // blockBreaks passes empty lines (up to indent spaces each), recording
    // their line breaks.
    priv fn blockBreaks(ref self, int indent, ref StrBuf breaks) {
        loop {
            while self.col < indent && self.peek(0) == 32 { ref self.forward(1); }
            if isBreakB(self.peek(0)) {
                ref self.lineBreak();
                ref breaks.writeByte(10);
                continue;
            }
            // a line of only spaces and tabs (past the indentation) is still empty
            if self.col < indent && self.peek(0) == 9 {
                var k = 0;
                while isBlankB(self.peek(k)) { k += 1; }
                if self.peek(k) < 0 || isBreakB(self.peek(k)) {
                    ref self.forward(k);
                    continue;
                }
            }
            break;
        }
    }

    priv fn scanFlowScalar(ref self, bool double) unsafe {
        let l = self.line;
        let co = self.col;
        let quote = self.peek(0);
        ref self.forward(1);
        var out = StrBuf.new();
        loop {
            // non-space characters
            loop {
                let c = self.peek(0);
                if c < 0 {
                    ref self.failAt(l, co, "found unexpected end of stream in a quoted scalar");
                    return;
                }
                if !double && c == 39 && self.peek(1) == 39 {
                    ref out.writeByte(39);
                    ref self.forward(2);
                } else if c == quote {
                    break;
                } else if double && c == 92 {
                    let e = self.peek(1);
                    if isBreakB(e) {
                        ref self.forward(1);
                        ref self.lineBreak();
                        ref self.flowBreaks(ref out, false);
                        if self.failed { return; }
                        continue;
                    }
                    ref self.forward(2);
                    if e == 48 { ref out.writeByte(0); }
                    else if e == 97 { ref out.writeByte(7); }
                    else if e == 98 { ref out.writeByte(8); }
                    else if e == 116 || e == 9 { ref out.writeByte(9); }
                    else if e == 110 { ref out.writeByte(10); }
                    else if e == 118 { ref out.writeByte(11); }
                    else if e == 102 { ref out.writeByte(12); }
                    else if e == 114 { ref out.writeByte(13); }
                    else if e == 101 { ref out.writeByte(27); }
                    else if e == 32 { ref out.writeByte(32); }
                    else if e == 34 { ref out.writeByte(34); }
                    else if e == 47 { ref out.writeByte(47); }
                    else if e == 92 { ref out.writeByte(92); }
                    else if e == 78 { ref out.writeChar('\u{85}'); }
                    else if e == 95 { ref out.writeChar('\u{a0}'); }
                    else if e == 76 { ref out.writeChar('\u{2028}'); }
                    else if e == 80 { ref out.writeChar('\u{2029}'); }
                    else if e == 120 || e == 117 || e == 85 {
                        let len = e == 120 ? 2 : (e == 117 ? 4 : 8);
                        var v = 0;
                        var k = 0;
                        while k < len {
                            let h = hexDigit(self.peek(k));
                            if h < 0 {
                                ref self.fail("expected {len} hex digits in an escape");
                                return;
                            }
                            v = v * 16 + h;
                            k += 1;
                        }
                        if v > 0x10FFFF || (v >= 0xD800 && v <= 0xDFFF) {
                            ref self.fail("an escape names an invalid code point");
                            return;
                        }
                        ref self.forward(len);
                        ref out.writeChar(char(u32(v)));
                    } else {
                        ref self.fail("found unknown escape character");
                        return;
                    }
                } else if c == 32 || c == 9 || isBreakB(c) {
                    break;
                } else {
                    // a run of ordinary bytes
                    let start = self.i;
                    while self.i < self.n {
                        let d = int(self.p[self.i]);
                        if d == quote || d == 92 || d == 32 || d == 9 || d == 10 || d == 13 || d == 39 { break; }
                        ref self.forward(1);
                    }
                    if self.i == start {
                        ref out.writeByte(u8.wrap(c));
                        ref self.forward(1);
                    } else {
                        ref out.writeBytes(mem.offset(self.p, start), self.i - start);
                    }
                }
            }
            if self.peek(0) == quote { break; }
            // spaces and line breaks
            var ws = StrBuf.new();
            while isBlankB(self.peek(0)) {
                ref ws.writeByte(u8.wrap(self.peek(0)));
                ref self.forward(1);
            }
            if self.peek(0) < 0 {
                ref self.failAt(l, co, "found unexpected end of stream in a quoted scalar");
                return;
            }
            if isBreakB(self.peek(0)) {
                ref self.lineBreak();
                ref self.flowBreaks(ref out, true);
                if self.failed { return; }
            } else {
                ref out.write(ws.str());
            }
        }
        ref self.forward(1);
        ref self.tokens.push(Tok { kind: T_SCALAR, value: ref out.take(), style: double ? ScalarStyle.DoubleQuoted : ScalarStyle.SingleQuoted, line: l, col: co });
    }

    // flowBreaks folds the line breaks inside a quoted scalar: one break is
    // a space, more are their count less one (fold false: the escaped
    // break, which adds nothing).
    priv fn flowBreaks(ref self, ref StrBuf out, bool fold) {
        var breaks = 0;
        loop {
            if self.col == 0 && (self.peek(0) == 45 || self.peek(0) == 46) && self.peek(1) == self.peek(0) && self.peek(2) == self.peek(0) && self.blankOrEnd(3) {
                ref self.fail("found a document marker inside a quoted scalar");
                return;
            }
            var spaces = 0;
            while self.peek(0) == 32 {
                ref self.forward(1);
                spaces += 1;
            }
            while isBlankB(self.peek(0)) { ref self.forward(1); }
            if isBreakB(self.peek(0)) {
                ref self.lineBreak();
                breaks += 1;
                continue;
            }
            if self.flowLevel == 0 && spaces <= self.indent && self.peek(0) >= 0 {
                ref self.fail("a quoted scalar's lines must be indented more than the block it is in");
                return;
            }
            break;
        }
        if breaks == 0 {
            if fold { ref out.writeByte(32); }
        } else {
            ref out.writeRepeat(10, breaks);
        }
    }

    priv fn scanPlain(ref self) unsafe {
        let l = self.line;
        let co = self.col;
        var out = StrBuf.new();
        let indent = self.indent + 1;
        var spaces = StrBuf.new();
        loop {
            if self.peek(0) == 35 { break; }
            let start = self.i;
            loop {
                let c = self.peek(0);
                if c < 0 || c == 32 || c == 9 || isBreakB(c) { break; }
                if c == 58 {
                    let d = self.peek(1);
                    if d < 0 || d == 32 || d == 9 || isBreakB(d) || (self.flowLevel > 0 && isFlowInd(d)) { break; }
                }
                if self.flowLevel > 0 && isFlowInd(c) { break; }
                ref self.forward(1);
            }
            if self.i == start { break; }
            self.allowSimpleKey = false;
            ref out.write(spaces.str());
            ref spaces.clear();
            ref out.writeBytes(mem.offset(self.p, start), self.i - start);
            // spaces and line breaks
            var ws = StrBuf.new();
            while isBlankB(self.peek(0)) {
                ref ws.writeByte(u8.wrap(self.peek(0)));
                ref self.forward(1);
            }
            if isBreakB(self.peek(0)) {
                ref self.lineBreak();
                self.allowSimpleKey = true;
                if self.atDocMarker() { break; }
                var breaks = 0;
                loop {
                    while isBlankB(self.peek(0)) { ref self.forward(1); }
                    if isBreakB(self.peek(0)) {
                        ref self.lineBreak();
                        breaks += 1;
                        if self.atDocMarker() { break; }
                        continue;
                    }
                    break;
                }
                if self.atDocMarker() { break; }
                if breaks == 0 { ref spaces.writeByte(32); } else { ref spaces.writeRepeat(10, breaks); }
            } else {
                if ws.len() == 0 { break; }
                ref spaces.write(ws.str());
            }
            if self.peek(0) == 35 || (self.flowLevel == 0 && self.col < indent) { break; }
        }
        ref self.tokens.push(Tok { kind: T_SCALAR, value: ref out.take(), style: ScalarStyle.Plain, line: l, col: co });
    }

    priv fn atDocMarker(view self) : bool {
        self.col == 0 && (self.peek(0) == 45 || self.peek(0) == 46) && self.peek(1) == self.peek(0) && self.peek(2) == self.peek(0) && self.blankOrEnd(3)
    }
}

fn isWordB(int c) : bool { (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45 || c == 95 }

fn hexDigit(int c) : int {
    if c >= 48 && c <= 57 { return c - 48; }
    if c >= 97 && c <= 102 { return c - 87; }
    if c >= 65 && c <= 70 { return c - 55; }
    -1
}
