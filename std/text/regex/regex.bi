// regex: regular expressions over UTF-8 text, in time linear in the input.
//
//   let re = regex.compile(r"(?<user>\w+)@(?<host>\w+)\.com")?;
//   if re.isMatch(text) { ... }
//   for m in re.findAll(text) { print("{m.start}..{m.end} {m.text()}"); }
//   let c = re.captures(text);
//   if c != null { print(c.text(1)); }
//   let out = re.replaceAll(text, r"${user} at ${host}");
//
// A pattern compiles to a Thompson NFA. A search runs a lazy DFA where it
// can: forward to the end of the leftmost match, then backward over the
// reversed pattern to its start. Capture groups come from a bounded
// backtracker on short matches and from a Pike VM otherwise. Each of them
// visits an (instruction, position) pair at most once, so no pattern can
// make a search take more than O(pattern * input) steps. A literal prefix,
// or a literal every match must contain, is found with memchr first.

@cname("memchr") extern c fn cMemchr(*u8 s, i32 c, int n) : *u8;

// RegexError is what compile returns for a pattern it can't use. pos is a
// byte offset into the pattern.
enum RegexError {
    Syntax(int pos, str message),
    TooBig(int size),
}

impl RegexError {
    // message is the error as one line of text.
    fn message(view self) : str {
        match self {
            Syntax(pos, msg) => "{msg} at position {pos}",
            TooBig(n) => "pattern too large: {n} instructions, more than {MAX_INSTS}",
        }
    }
}

const MAX_INSTS = 50000;
const MAX_REPEAT = 1000;
const MAX_DEPTH = 200;
const MAX_CP = 0x10FFFF;
const INVALID = 0x110000;   // what a byte that isn't UTF-8 decodes to: no class holds it
const ONE_BYTE = 0x100000000;   // width 1 in a packed decode result

// AST node kinds
const N_EMPTY = 0;
const N_LIT = 1;     // a: code point
const N_CLASS = 2;   // a: class index
const N_ASSERT = 3;  // a: assertion kind
const N_GROUP = 4;   // a: capture index, c: child
const N_CAT = 5;     // a, b: children kids[a .. a + b]
const N_ALT = 6;
const N_REPEAT = 7;  // a: min, b: max (-1 none), c: child

// instructions
const OP_CHAR = 0;    // a code point in [x, y]
const OP_CLASS = 1;   // a code point in one of y ranges at ranges[x]
const OP_SPLIT = 2;   // continue at x, then at y
const OP_JMP = 3;
const OP_SAVE = 4;    // slot x = position
const OP_ASSERT = 5;  // assertion x holds here
const OP_MATCH = 6;

// assertions
const AS_BOT = 0;     // \A, or ^ without (?m)
const AS_EOT = 1;     // \z, or $ without (?m)
const AS_BOL = 2;     // ^ with (?m)
const AS_EOL = 3;     // $ with (?m)
const AS_WORD = 4;    // \b
const AS_NWORD = 5;   // \B

// ---------------------------------------------------------------- UTF-8

// decodeAt decodes the code point at i, before n, packed as cp | width << 32.
// A byte that does not start a valid sequence decodes as INVALID, width 1.
fn decodeAt(*u8 h, int i, int n) : int unsafe {
    let b0 = int(h[i]);
    if b0 < 0x80 { return b0 | ONE_BYTE; }
    if b0 < 0xC2 || b0 > 0xF4 { return INVALID | ONE_BYTE; }
    if b0 < 0xE0 {
        if i + 1 >= n { return INVALID | ONE_BYTE; }
        let b1 = int(h[i + 1]);
        if (b1 & 0xC0) != 0x80 { return INVALID | ONE_BYTE; }
        return (((b0 & 0x1F) << 6) | (b1 & 0x3F)) | (2 * ONE_BYTE);
    }
    if b0 < 0xF0 {
        if i + 2 >= n { return INVALID | ONE_BYTE; }
        let b1 = int(h[i + 1]);
        let b2 = int(h[i + 2]);
        if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 { return INVALID | ONE_BYTE; }
        let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F);
        if cp < 0x800 || (cp >= 0xD800 && cp <= 0xDFFF) { return INVALID | ONE_BYTE; }
        return cp | (3 * ONE_BYTE);
    }
    if i + 3 >= n { return INVALID | ONE_BYTE; }
    let b1 = int(h[i + 1]);
    let b2 = int(h[i + 2]);
    let b3 = int(h[i + 3]);
    if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80 { return INVALID | ONE_BYTE; }
    let cp = ((b0 & 0x07) << 18) | ((b1 & 0x3F) << 12) | ((b2 & 0x3F) << 6) | (b3 & 0x3F);
    if cp < 0x10000 || cp > MAX_CP { return INVALID | ONE_BYTE; }
    cp | (4 * ONE_BYTE)
}

// decodeBefore decodes the code point that ends at i (i > 0), packed as
// decodeAt packs it, splitting bytes the same way decodeAt does.
fn decodeBefore(*u8 h, int i) : int unsafe {
    let b = int(h[i - 1]);
    if b < 0x80 { return b | ONE_BYTE; }
    var j = i - 1;
    var k = 0;
    while j > 0 && k < 3 && (int(h[j]) & 0xC0) == 0x80 {
        j -= 1;
        k += 1;
    }
    let cw = decodeAt(h, j, i);
    if j + (cw >> 32) == i { return cw; }
    INVALID | ONE_BYTE
}

fn isWordChar(int c) : bool {
    (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c == 95
}

fn writeCp(ref StrBuf b, int c) { ref b.writeChar(char(u32(c))); }

// ---------------------------------------------------------------- case folding

// Folder holds the simple case folds: pairs of neighbouring code points,
// blocks a fixed distance from their lower case, and the few code points
// that fold together in threes or fours (k, K and the Kelvin sign).
struct Folder {
    List<int> pairs;     // first, last: upper case at even offsets from first
    List<int> offsets;   // first, last, distance to the lower case
    List<int> groups;    // members, each group ending in 0
    List<int> windows;   // first, last: the only code points with a fold
}

fn makeFolder() : Folder {
    Folder {
        pairs: [0x100, 0x12F, 0x132, 0x137, 0x139, 0x148, 0x14A, 0x177, 0x179, 0x17E,
            0x1CD, 0x1DC, 0x1DE, 0x1EF, 0x1F8, 0x21F, 0x222, 0x233, 0x246, 0x24F,
            0x370, 0x373, 0x3D8, 0x3EF, 0x460, 0x481, 0x48A, 0x4BF, 0x4C1, 0x4CE,
            0x4D0, 0x52F, 0x1E00, 0x1E95, 0x1EA0, 0x1EFF, 0x2C80, 0x2CE3,
            0xA640, 0xA66D, 0xA680, 0xA69B, 0xA722, 0xA72F, 0xA732, 0xA76F],
        offsets: [0x41, 0x5A, 32, 0xC0, 0xD6, 32, 0xD8, 0xDE, 32, 0x386, 0x386, 38,
            0x388, 0x38A, 37, 0x38C, 0x38C, 64, 0x38E, 0x38F, 63, 0x391, 0x3A1, 32,
            0x3A3, 0x3AB, 32, 0x400, 0x40F, 80, 0x410, 0x42F, 32, 0x531, 0x556, 48,
            0x10A0, 0x10C5, 7264, 0x1F08, 0x1F0F, -8, 0x1F18, 0x1F1D, -8,
            0x1F28, 0x1F2F, -8, 0x1F38, 0x1F3F, -8, 0x1F48, 0x1F4D, -8,
            0x1F68, 0x1F6F, -8, 0x2160, 0x216F, 16, 0x24B6, 0x24CF, 26,
            0x2C00, 0x2C2F, 48, 0xFF21, 0xFF3A, 32, 0x10400, 0x10427, 40],
        groups: [0x4B, 0x6B, 0x212A, 0, 0x53, 0x73, 0x17F, 0, 0xC5, 0xE5, 0x212B, 0,
            0xB5, 0x39C, 0x3BC, 0, 0x3A9, 0x3C9, 0x2126, 0, 0x3A3, 0x3C2, 0x3C3, 0,
            0xDF, 0x1E9E, 0, 0xFF, 0x178, 0, 0x398, 0x3B8, 0x3D1, 0x3F4, 0,
            0x392, 0x3B2, 0x3D0, 0, 0x395, 0x3B5, 0x3F5, 0, 0x399, 0x3B9, 0x345, 0x1FBE, 0,
            0x39A, 0x3BA, 0x3F0, 0, 0x3A0, 0x3C0, 0x3D6, 0, 0x3A1, 0x3C1, 0x3F1, 0,
            0x3A6, 0x3C6, 0x3D5, 0, 0x1E60, 0x1E61, 0x1E9B, 0,
            0x1C4, 0x1C5, 0x1C6, 0, 0x1C7, 0x1C8, 0x1C9, 0, 0x1CA, 0x1CB, 0x1CC, 0,
            0x1F1, 0x1F2, 0x1F3, 0],
        windows: [0x41, 0x7A, 0xB5, 0xB5, 0xC0, 0x24F, 0x345, 0x345, 0x370, 0x3FF,
            0x400, 0x52F, 0x531, 0x586, 0x10A0, 0x10C5, 0x1E00, 0x1FFF,
            0x2126, 0x212B, 0x2160, 0x217F, 0x24B6, 0x24E9, 0x2C00, 0x2C5F,
            0x2C80, 0x2CE3, 0x2D00, 0x2D25, 0xA640, 0xA69B, 0xA722, 0xA76F,
            0xFF21, 0xFF5A, 0x10400, 0x1044F],
    }
}

impl Folder {
    // other is c's simple case partner, or c.
    fn other(view self, int c) : int {
        var i = 0;
        while i < self.offsets.len {
            let lo = self.offsets[i];
            let hi = self.offsets[i + 1];
            let d = self.offsets[i + 2];
            if c >= lo && c <= hi { return c + d; }
            if c >= lo + d && c <= hi + d { return c - d; }
            i += 3;
        }
        i = 0;
        while i < self.pairs.len {
            let a = self.pairs[i];
            if c >= a && c <= self.pairs[i + 1] {
                let o = a + ((c - a) ^ 1);
                return o <= self.pairs[i + 1] ? o : c;
            }
            i += 2;
        }
        c
    }

    // orbit appends every code point that folds together with c, c too.
    fn orbit(view self, int c, ref List<int> out) {
        ref out.push(c);
        let o = self.other(c);
        if o != c { ref out.push(o); }
        var i = 0;
        while i < self.groups.len {
            var j = i;
            var hit = false;
            while self.groups[j] != 0 {
                if self.groups[j] == c || self.groups[j] == o { hit = true; }
                j += 1;
            }
            if hit {
                for k in i..j {
                    let g = self.groups[k];
                    if g != c && g != o { ref out.push(g); }
                }
            }
            i = j + 1;
        }
    }

    // addRange appends [lo, hi] and the folds of its members as ranges.
    fn addRange(view self, ref List<int> rs, int lo, int hi) {
        ref rs.push(lo);
        ref rs.push(hi);
        var w = 0;
        var orb = List<int>();
        while w < self.windows.len {
            let a = max(lo, self.windows[w]);
            let b = min(hi, self.windows[w + 1]);
            var c = a;
            while c <= b {
                ref orb.clear();
                self.orbit(c, ref orb);
                for f in orb {
                    if f < lo || f > hi {
                        ref rs.push(f);
                        ref rs.push(f);
                    }
                }
                c += 1;
            }
            w += 2;
        }
    }
}

// ---------------------------------------------------------------- ranges

// normalize sorts lo, hi pairs and merges those that touch.
fn normalize(view List<int> rs) : List<int> {
    var packed = List<int>.withCapacity(rs.len / 2);
    var i = 0;
    while i < rs.len {
        ref packed.push((rs[i] << 24) | rs[i + 1]);
        i += 2;
    }
    ref packed.sort();
    var out = List<int>.withCapacity(rs.len);
    for v in packed {
        let lo = v >> 24;
        let hi = v & 0xFFFFFF;
        let n = out.len;
        if n > 0 && lo <= out[n - 1] + 1 {
            if hi > out[n - 1] { out[n - 1] = hi; }
        } else {
            ref out.push(lo);
            ref out.push(hi);
        }
    }
    out
}

// complement gives the code points of [0, MAX_CP] outside normalized rs.
fn complement(view List<int> rs) : List<int> {
    var out = List<int>();
    var next = 0;
    var i = 0;
    while i < rs.len {
        if rs[i] > next {
            ref out.push(next);
            ref out.push(rs[i] - 1);
        }
        next = rs[i + 1] + 1;
        i += 2;
    }
    if next <= MAX_CP {
        ref out.push(next);
        ref out.push(MAX_CP);
    }
    out
}

// addPerl appends the ranges of \d, \w or \s (ASCII, as in RE2 and Go), or
// of their negations \D, \W, \S.
fn addPerl(ref List<int> rs, int c) {
    var p = List<int>();
    let lc = c | 32;
    if lc == 100 {
        p = [48, 57];
    } else if lc == 119 {
        p = [48, 57, 65, 90, 95, 95, 97, 122];
    } else {
        p = [9, 13, 32, 32];
    }
    if c != lc { p = complement(p); }
    ref rs.append(p);
}

// posixClass gives the ranges of [:name:], or an empty list for an unknown name.
fn posixClass(view str name) : List<int> {
    if name == "alnum" { return [48, 57, 65, 90, 97, 122]; }
    if name == "alpha" { return [65, 90, 97, 122]; }
    if name == "ascii" { return [0, 127]; }
    if name == "blank" { return [9, 9, 32, 32]; }
    if name == "cntrl" { return [0, 31, 127, 127]; }
    if name == "digit" { return [48, 57]; }
    if name == "graph" { return [33, 126]; }
    if name == "lower" { return [97, 122]; }
    if name == "print" { return [32, 126]; }
    if name == "punct" { return [33, 47, 58, 64, 91, 96, 123, 126]; }
    if name == "space" { return [9, 13, 32, 32]; }
    if name == "upper" { return [65, 90]; }
    if name == "word" { return [48, 57, 65, 90, 95, 95, 97, 122]; }
    if name == "xdigit" { return [48, 57, 65, 70, 97, 102]; }
    List<int>()
}

// ---------------------------------------------------------------- parser

struct Node {
    int kind;
    int a = 0;
    int b = 0;
    int c = 0;
    bool greedy = true;
}

struct Parser {
    *u8 p;
    int n;
    int i = 0;
    bool icase = false;
    bool multi = false;
    bool dotall = false;
    bool verbose = false;
    int depth = 0;
    List<Node> nodes = [];
    List<int> kids = [];
    List<int> cls = [];      // every class's ranges, as lo, hi pairs
    List<int> clsAt = [];    // class k: clsAt[2k] pairs from cls[clsAt[2k + 1]]
    int ncap = 1;
    List<str> names = [""];
    Folder? folder = null;
    int rmin = 0;            // the counts tryCounts read
    int rmax = 0;
}

fn syntax(int pos, str msg) : RegexError { RegexError.Syntax(pos, msg) }

impl Parser {
    fn node(ref self, int kind, int a, int b, int c, bool greedy) : int {
        ref self.nodes.push(Node { kind: kind, a: a, b: b, c: c, greedy: greedy });
        self.nodes.len - 1
    }

    fn listNode(ref self, int kind, view List<int> items) : int {
        let at = self.kids.len;
        ref self.kids.append(items);
        ref self.node(kind, at, items.len, 0, true)
    }

    fn peek(view self, int k) : int unsafe { self.i + k < self.n ? int(self.p[self.i + k]) : -1 }

    fn fold(ref self) : Folder {
        if self.folder == null { self.folder = makeFolder(); }
        self.folder ?? makeFolder()
    }

    // classNode adds a class of ranges rs (normalized) and returns its node.
    fn classNode(ref self, view List<int> rs) : int {
        let k = self.clsAt.len / 2;
        ref self.clsAt.push(rs.len / 2);
        ref self.clsAt.push(self.cls.len);
        ref self.cls.append(rs);
        ref self.node(N_CLASS, k, 0, 0, true)
    }

    // litNode is a node matching code point c, folded when (?i) is on.
    fn litNode(ref self, int c) : int {
        if self.icase {
            var orb = List<int>();
            let f = ref self.fold();
            f.orbit(c, ref orb);
            if orb.len > 1 {
                var rs = List<int>();
                for o in orb {
                    ref rs.push(o);
                    ref rs.push(o);
                }
                return ref self.classNode(normalize(rs));
            }
        }
        ref self.node(N_LIT, c, 0, 0, true)
    }

    // skipSpace skips whitespace and # comments under (?x).
    fn skipSpace(ref self) {
        if !self.verbose { return; }
        loop {
            let c = self.peek(0);
            if c == 32 || (c >= 9 && c <= 13) {
                self.i += 1;
            } else if c == int('#') {
                while self.i < self.n && self.peek(0) != 10 { self.i += 1; }
            } else {
                return;
            }
        }
    }

    fn parseAlt(ref self) : int ! RegexError {
        var alts = List<int>();
        let first = ref self.parseCat()?;
        ref alts.push(first);
        while self.peek(0) == int('|') {
            self.i += 1;
            let next = ref self.parseCat()?;
            ref alts.push(next);
        }
        if alts.len == 1 { return alts[0]; }
        ref self.listNode(N_ALT, alts)
    }

    fn parseCat(ref self) : int ! RegexError {
        var items = List<int>();
        loop {
            ref self.skipSpace();
            let c = self.peek(0);
            if c < 0 || c == int('|') || c == int(')') { break; }
            var atom = ref self.parseAtom()?;
            if atom < 0 { continue; }   // (?i) and the like: flags only
            atom = ref self.parseRepeats(atom)?;
            ref items.push(atom);
        }
        if items.len == 0 { return ref self.node(N_EMPTY, 0, 0, 0, true); }
        if items.len == 1 { return items[0]; }
        ref self.listNode(N_CAT, items)
    }

    // tryCounts reads {n}, {n,} or {n,m} at j into rmin and rmax and returns
    // the index after it, or -1 when j holds no such counts.
    fn tryCounts(ref self, int j) : int unsafe {
        var k = j + 1;
        var lo = -1;
        while k < self.n && self.p[k] >= 48 && self.p[k] <= 57 {
            lo = (lo < 0 ? 0 : lo) * 10 + int(self.p[k]) - 48;
            if lo > 100000 { lo = 100000; }
            k += 1;
        }
        if lo < 0 || k >= self.n { return -1; }
        var hi = lo;
        if self.p[k] == 44 {
            k += 1;
            hi = -1;
            while k < self.n && self.p[k] >= 48 && self.p[k] <= 57 {
                hi = (hi < 0 ? 0 : hi) * 10 + int(self.p[k]) - 48;
                if hi > 100000 { hi = 100000; }
                k += 1;
            }
        }
        if k >= self.n || self.p[k] != 125 { return -1; }
        self.rmin = lo;
        self.rmax = hi;
        k + 1
    }

    fn parseRepeats(ref self, int atom) : int ! RegexError unsafe {
        var a = atom;
        loop {
            ref self.skipSpace();
            let at = self.i;
            let c = self.peek(0);
            var lo = 0;
            var hi = -1;
            if c == int('*') {
                self.i += 1;
            } else if c == int('+') {
                lo = 1;
                self.i += 1;
            } else if c == int('?') {
                hi = 1;
                self.i += 1;
            } else if c == int('{') {
                let end = ref self.tryCounts(self.i);
                if end < 0 { break; }
                lo = self.rmin;
                hi = self.rmax;
                if lo > MAX_REPEAT || hi > MAX_REPEAT {
                    return syntax(at, "repeat count above {MAX_REPEAT}");
                }
                if hi >= 0 && hi < lo { return syntax(at, "repeat counts out of order"); }
                self.i = end;
            } else {
                break;
            }
            var greedy = true;
            if self.peek(0) == int('?') {
                greedy = false;
                self.i += 1;
            } else if self.peek(0) == int('+') {
                return syntax(self.i, "possessive repetition is not supported");
            }
            a = ref self.node(N_REPEAT, lo, hi, a, greedy);
        }
        a
    }

    fn nextChar(ref self) : int ! RegexError unsafe {
        let cw = decodeAt(self.p, self.i, self.n);
        let c = cw & 0xFFFFFFFF;
        if c == INVALID { return syntax(self.i, "invalid UTF-8"); }
        self.i += cw >> 32;
        c
    }

    // parseAtom parses one atom, or a flag group like (?i) and returns -1.
    fn parseAtom(ref self) : int ! RegexError unsafe {
        let at = self.i;
        let c = self.peek(0);
        if c == int('(') { return ref self.parseGroup(); }
        if c == int('[') {
            self.i += 1;
            return ref self.parseClass(at);
        }
        if c == int('.') {
            self.i += 1;
            var List<int> rs = [0, MAX_CP];
            if !self.dotall { rs = [0, 9, 11, MAX_CP]; }
            return ref self.classNode(rs);
        }
        if c == int('^') {
            self.i += 1;
            return ref self.node(N_ASSERT, self.multi ? AS_BOL : AS_BOT, 0, 0, true);
        }
        if c == int('$') {
            self.i += 1;
            return ref self.node(N_ASSERT, self.multi ? AS_EOL : AS_EOT, 0, 0, true);
        }
        if c == int('\\') { return ref self.parseEscape(); }
        if c == int('*') || c == int('+') || c == int('?') || (c == int('{') && ref self.tryCounts(self.i) >= 0) {
            return syntax(at, "repetition without an expression");
        }
        let cp = ref self.nextChar()?;
        ref self.litNode(cp)
    }

    fn parseGroup(ref self) : int ! RegexError unsafe {
        let at = self.i;
        self.i += 1;
        let icase = self.icase;
        let multi = self.multi;
        let dotall = self.dotall;
        let verbose = self.verbose;
        var cap = -1;
        if self.peek(0) == int('?') {
            self.i += 1;
            let c = self.peek(0);
            if c == int('<') || (c == int('P') && self.peek(1) == int('<')) {
                if c == int('P') { self.i += 1; }
                self.i += 1;
                let d = self.peek(0);
                if d == int('=') || d == int('!') { return syntax(at, "look-behind is not supported"); }
                let from = self.i;
                while self.i < self.n && self.peek(0) != int('>') {
                    let e = self.peek(0);
                    if !(isWordChar(e) && (self.i > from || e < 48 || e > 57)) {
                        return syntax(self.i, "invalid character in group name");
                    }
                    self.i += 1;
                }
                if self.i >= self.n { return syntax(from, "unclosed group name"); }
                if self.i == from { return syntax(from, "empty group name"); }
                let name = core.strFromBytes(mem.offset(self.p, from), self.i - from);
                if self.names.contains(name) { return syntax(from, "duplicate group name {name}"); }
                self.i += 1;
                cap = self.ncap;
                self.ncap += 1;
                ref self.names.push(name);
            } else if c == int('=') || c == int('!') {
                return syntax(at, "look-ahead is not supported");
            } else if c == int('>') {
                return syntax(at, "atomic groups are not supported");
            } else {
                var neg = false;
                var any = false;
                loop {
                    let f = self.peek(0);
                    if f < 0 { return syntax(at, "unclosed group"); }
                    if f == int('-') {
                        if neg { return syntax(self.i, "flags negated twice"); }
                        neg = true;
                    } else if f == int('i') {
                        self.icase = !neg;
                        any = true;
                    } else if f == int('m') {
                        self.multi = !neg;
                        any = true;
                    } else if f == int('s') {
                        self.dotall = !neg;
                        any = true;
                    } else if f == int('x') {
                        self.verbose = !neg;
                        any = true;
                    } else if f == int(':') || f == int(')') {
                        if !any && (neg || f == int(')')) { return syntax(self.i, "missing flags"); }
                        self.i += 1;
                        if f == int(')') { return -1; }   // the flags last to the end of the enclosing group
                        break;
                    } else {
                        return syntax(self.i, "unknown flag");
                    }
                    self.i += 1;
                }
            }
        } else {
            cap = self.ncap;
            self.ncap += 1;
            ref self.names.push("");
        }
        self.depth += 1;
        if self.depth > MAX_DEPTH { return syntax(at, "groups nested too deeply"); }
        let body = ref self.parseAlt()?;
        self.depth -= 1;
        if self.peek(0) != int(')') { return syntax(at, "unclosed group"); }
        self.i += 1;
        self.icase = icase;
        self.multi = multi;
        self.dotall = dotall;
        self.verbose = verbose;
        if cap < 0 { return body; }
        ref self.node(N_GROUP, cap, 0, body, true)
    }

    // hexDigits reads hex digits from j up to stop, returning the value or -1.
    fn hexDigits(view self, int j, int stop) : int unsafe {
        if j >= stop { return -1; }
        var v = 0;
        var k = j;
        while k < stop {
            let d = int(self.p[k]);
            var x = -1;
            if d >= 48 && d <= 57 { x = d - 48; }
            else if d >= 97 && d <= 102 { x = d - 87; }
            else if d >= 65 && d <= 70 { x = d - 55; }
            if x < 0 { return -1; }
            v = v * 16 + x;
            if v > MAX_CP { return INVALID; }
            k += 1;
        }
        v
    }

    // escapeChar reads the escape at i (just after the backslash at at) that
    // stands for one code point.
    fn escapeChar(ref self, int at) : int ! RegexError unsafe {
        let c = self.peek(0);
        if c < 0 { return syntax(at, "trailing backslash"); }
        self.i += 1;
        if c == int('a') { return 7; }
        if c == int('f') { return 12; }
        if c == int('t') { return 9; }
        if c == int('n') { return 10; }
        if c == int('r') { return 13; }
        if c == int('v') { return 11; }
        if c == int('e') { return 27; }
        if c == int('x') || c == int('u') {
            var v = -1;
            if self.peek(0) == int('{') {
                var k = self.i + 1;
                while k < self.n && self.p[k] != 125 { k += 1; }
                if k >= self.n { return syntax(at, "unclosed code point escape"); }
                v = self.hexDigits(self.i + 1, k);
                self.i = k + 1;
            } else {
                let len = c == int('x') ? 2 : 4;
                if self.i + len <= self.n { v = self.hexDigits(self.i, self.i + len); }
                self.i += len;
            }
            if v < 0 || v > MAX_CP || (v >= 0xD800 && v <= 0xDFFF) { return syntax(at, "invalid code point escape"); }
            return v;
        }
        if c >= int('1') && c <= int('9') { return syntax(at, "backreferences are not supported"); }
        if c == int('p') || c == int('P') { return syntax(at, "Unicode classes (\\p) are not supported"); }
        if c < 128 && (c == 95 || !isWordChar(c)) { return c; }
        syntax(at, "invalid escape")
    }

    fn parseEscape(ref self) : int ! RegexError unsafe {
        let at = self.i;
        self.i += 1;
        let c = self.peek(0);
        var kind = -1;
        if c == int('b') { kind = AS_WORD; }
        else if c == int('B') { kind = AS_NWORD; }
        else if c == int('A') { kind = AS_BOT; }
        else if c == int('z') { kind = AS_EOT; }
        if kind >= 0 {
            self.i += 1;
            return ref self.node(N_ASSERT, kind, 0, 0, true);
        }
        let lc = c | 32;
        if lc == int('d') || lc == int('w') || lc == int('s') {
            self.i += 1;
            var rs = List<int>();
            addPerl(ref rs, c);
            return ref self.classNode(normalize(rs));
        }
        let cp = ref self.escapeChar(at)?;
        ref self.litNode(cp)
    }

    // classChar reads one member of a class: a code point, or -1 after
    // adding a \d-style class to rs.
    fn classChar(ref self, ref List<int> rs) : int ! RegexError unsafe {
        if self.peek(0) != int('\\') { return ref self.nextChar(); }
        let at = self.i;
        self.i += 1;
        let c = self.peek(0);
        let lc = c | 32;
        if lc == int('d') || lc == int('w') || lc == int('s') {
            self.i += 1;
            addPerl(ref rs, c);
            return -1;
        }
        if c == int('b') {
            self.i += 1;
            return 8;
        }
        ref self.escapeChar(at)
    }

    // addFolded adds [lo, hi] to rs, with its case folds under (?i).
    fn addFolded(ref self, ref List<int> rs, int lo, int hi) {
        if self.icase {
            let f = ref self.fold();
            f.addRange(ref rs, lo, hi);
        } else {
            ref rs.push(lo);
            ref rs.push(hi);
        }
    }

    // parseClass parses a [...] class whose [ is at at.
    fn parseClass(ref self, int at) : int ! RegexError unsafe {
        var neg = false;
        if self.peek(0) == int('^') {
            neg = true;
            self.i += 1;
        }
        var rs = List<int>();
        var first = true;
        loop {
            let c = self.peek(0);
            if c < 0 { return syntax(at, "unclosed character class"); }
            if c == int(']') && !first {
                self.i += 1;
                break;
            }
            first = false;
            if c == int('[') && self.peek(1) == int(':') {
                var k = self.i + 2;
                while k + 1 < self.n && !(self.p[k] == 58 && self.p[k + 1] == 93) && self.p[k] != 93 { k += 1; }
                if k + 1 < self.n && self.p[k] == 58 && self.p[k + 1] == 93 {
                    var from = self.i + 2;
                    var pneg = false;
                    if self.p[from] == 94 {
                        pneg = true;
                        from += 1;
                    }
                    let name = core.strFromBytes(mem.offset(self.p, from), k - from);
                    var pr = posixClass(name);
                    if pr.isEmpty() { return syntax(self.i, "unknown POSIX class [:{name}:]"); }
                    if pneg {
                        ref rs.append(complement(pr));
                    } else {
                        var j = 0;
                        while j < pr.len {
                            ref self.addFolded(ref rs, pr[j], pr[j + 1]);
                            j += 2;
                        }
                    }
                    self.i = k + 2;
                    continue;
                }
            }
            let lat = self.i;
            let lo = ref self.classChar(ref rs)?;
            if lo < 0 { continue; }
            var hi = lo;
            if self.peek(0) == int('-') && self.peek(1) >= 0 && self.peek(1) != int(']') {
                self.i += 1;
                hi = ref self.classChar(ref rs)?;
                if hi < 0 { return syntax(lat, "invalid range: a class can't end it"); }
                if hi < lo { return syntax(lat, "invalid range: its end comes before its start"); }
            }
            ref self.addFolded(ref rs, lo, hi);
        }
        var norm = normalize(rs);
        if neg { norm = complement(norm); }
        ref self.classNode(norm)
    }

    // ---------------------------------------------------------------- analysis

    // prefix appends the literal every match of node id starts with, and
    // reports whether that literal is all of the node.
    fn prefix(view self, int id, ref StrBuf b) : bool {
        let nd = self.nodes[id];
        if nd.kind == N_LIT {
            writeCp(ref b, nd.a);
            return true;
        }
        if nd.kind == N_EMPTY || nd.kind == N_ASSERT { return true; }
        if nd.kind == N_GROUP { return self.prefix(nd.c, ref b); }
        if nd.kind == N_CAT {
            for k in 0..nd.b {
                if !self.prefix(self.kids[nd.a + k], ref b) { return false; }
            }
            return true;
        }
        if nd.kind == N_REPEAT && nd.a >= 1 { self.prefix(nd.c, ref b); }
        false
    }

    // literal appends node id's text and reports true when the node matches
    // exactly that literal and nothing else (no assertions, no choices).
    fn literal(view self, int id, ref StrBuf b) : bool {
        let nd = self.nodes[id];
        if nd.kind == N_LIT {
            writeCp(ref b, nd.a);
            return true;
        }
        if nd.kind == N_EMPTY { return true; }
        if nd.kind == N_GROUP { return self.literal(nd.c, ref b); }
        if nd.kind == N_CAT {
            for k in 0..nd.b {
                if !self.literal(self.kids[nd.a + k], ref b) { return false; }
            }
            return true;
        }
        if nd.kind == N_REPEAT && nd.a == nd.b {
            for k in 0..nd.a {
                if !self.literal(nd.c, ref b) { return false; }
            }
            return true;
        }
        false
    }

    // required is the longest literal that every match contains, or "".
    fn required(view self, int root) : str {
        var id = root;
        while self.nodes[id].kind == N_GROUP { id = self.nodes[id].c; }
        let nd = self.nodes[id];
        if nd.kind != N_CAT {
            var b = StrBuf.new();
            return self.literal(id, ref b) ? ref b.take() : "";
        }
        var best = "";
        var run = StrBuf.new();
        for k in 0..nd.b {
            let kid = self.kids[nd.a + k];
            if self.nodes[kid].kind == N_ASSERT { continue; }
            var t = StrBuf.new();
            if self.literal(kid, ref t) {
                ref run.write(ref t.take());
            } else {
                if run.len() > best.len { best = run.str(); }
                ref run.clear();
            }
        }
        if run.len() > best.len { best = run.str(); }
        best
    }

    // anchored reports whether every match of node id starts at \A.
    fn anchored(view self, int id) : bool {
        let nd = self.nodes[id];
        if nd.kind == N_ASSERT { return nd.a == AS_BOT; }
        if nd.kind == N_GROUP { return self.anchored(nd.c); }
        if nd.kind == N_CAT { return nd.b > 0 && self.anchored(self.kids[nd.a]); }
        if nd.kind == N_ALT {
            for k in 0..nd.b {
                if !self.anchored(self.kids[nd.a + k]) { return false; }
            }
            return true;
        }
        if nd.kind == N_REPEAT { return nd.a >= 1 && self.anchored(nd.c); }
        false
    }

    fn hasAssert(view self) : bool {
        for nd in self.nodes {
            if nd.kind == N_ASSERT { return true; }
        }
        false
    }
}

// ---------------------------------------------------------------- programs

struct Prog {
    List<int> op = [];
    List<int> x = [];
    List<int> y = [];
    List<int> ranges = [];   // OP_CLASS ranges, lo, hi pairs
    List<int> clsOff = [];   // where the parser's class k went in ranges, or -1
    int start = 0;           // the anchored entry
    int startU = -1;         // the entry with a .*? loop in front
    bool needWord = false;   // has \b or \B
    bool needNl = false;     // has (?m) ^ or $
    bool needStart = false;  // has \A or ^
    bool tooBig = false;
}

impl Prog {
    fn len(view self) : int { self.op.len }

    fn emit(ref self, int op, int x, int y) : int {
        if self.op.len >= MAX_INSTS { self.tooBig = true; }
        ref self.op.push(op);
        ref self.x.push(x);
        ref self.y.push(y);
        self.op.len - 1
    }

    // compile emits node id of ps, reversed (for searching backwards) when rev.
    fn compile(ref self, view Parser ps, int id, bool rev) {
        if self.tooBig { return; }
        let nd = ps.nodes[id];
        let k = nd.kind;
        if k == N_LIT {
            ref self.emit(OP_CHAR, nd.a, nd.a);
        } else if k == N_CLASS {
            let cnt = ps.clsAt[2 * nd.a];
            let at = ps.clsAt[2 * nd.a + 1];
            if cnt == 1 {
                ref self.emit(OP_CHAR, ps.cls[at], ps.cls[at + 1]);
            } else {
                while self.clsOff.len <= nd.a { ref self.clsOff.push(-1); }
                if self.clsOff[nd.a] < 0 {
                    self.clsOff[nd.a] = self.ranges.len;
                    for j in 0..2 * cnt { ref self.ranges.push(ps.cls[at + j]); }
                }
                ref self.emit(OP_CLASS, self.clsOff[nd.a], cnt);
            }
        } else if k == N_ASSERT {
            var a = nd.a;
            if rev {
                if a == AS_BOT { a = AS_EOT; }
                else if a == AS_EOT { a = AS_BOT; }
                else if a == AS_BOL { a = AS_EOL; }
                else if a == AS_EOL { a = AS_BOL; }
            }
            if a == AS_BOT { self.needStart = true; }
            if a == AS_BOL {
                self.needStart = true;
                self.needNl = true;
            }
            if a == AS_EOL { self.needNl = true; }
            if a == AS_WORD || a == AS_NWORD { self.needWord = true; }
            ref self.emit(OP_ASSERT, a, 0);
        } else if k == N_GROUP {
            if !rev { ref self.emit(OP_SAVE, 2 * nd.a, 0); }
            ref self.compile(ps, nd.c, rev);
            if !rev { ref self.emit(OP_SAVE, 2 * nd.a + 1, 0); }
        } else if k == N_CAT {
            for j in 0..nd.b {
                let kid = rev ? ps.kids[nd.a + nd.b - 1 - j] : ps.kids[nd.a + j];
                ref self.compile(ps, kid, rev);
            }
        } else if k == N_ALT {
            var holes = List<int>();
            for j in 0..nd.b - 1 {
                let sp = ref self.emit(OP_SPLIT, 0, 0);
                self.x[sp] = sp + 1;
                ref self.compile(ps, ps.kids[nd.a + j], rev);
                ref holes.push(ref self.emit(OP_JMP, 0, 0));
                self.y[sp] = self.len();
            }
            ref self.compile(ps, ps.kids[nd.a + nd.b - 1], rev);
            for h in holes { self.x[h] = self.len(); }
        } else if k == N_REPEAT {
            ref self.compileRepeat(ps, nd, rev);
        }
    }

    fn compileRepeat(ref self, view Parser ps, Node nd, bool rev) {
        let lo = nd.a;
        let hi = nd.b;
        if hi < 0 {
            if lo == 0 {
                // L: split body, out; body; jmp L
                let sp = ref self.emit(OP_SPLIT, 0, 0);
                ref self.compile(ps, nd.c, rev);
                ref self.emit(OP_JMP, sp, 0);
                ref self.patch(sp, sp + 1, self.len(), nd.greedy);
            } else {
                for j in 0..lo - 1 { ref self.compile(ps, nd.c, rev); }
                // L: body; split L, out
                let top = self.len();
                ref self.compile(ps, nd.c, rev);
                let sp = ref self.emit(OP_SPLIT, 0, 0);
                ref self.patch(sp, top, sp + 1, nd.greedy);
            }
            return;
        }
        for j in 0..lo { ref self.compile(ps, nd.c, rev); }
        var holes = List<int>();
        for j in lo..hi {
            ref holes.push(ref self.emit(OP_SPLIT, 0, 0));
            ref self.compile(ps, nd.c, rev);
        }
        let out = self.len();
        for sp in holes { ref self.patch(sp, sp + 1, out, nd.greedy); }
    }

    // patch makes split sp prefer more (greedy) or out (lazy).
    fn patch(ref self, int sp, int more, int out, bool greedy) {
        self.x[sp] = greedy ? more : out;
        self.y[sp] = greedy ? out : more;
    }
}

// Raw views of a program's arrays, for the search loops.
struct Code {
    *int op;
    *int x;
    *int y;
    *int rg;
    int len;
}

fn codeOf(view Prog p) : Code {
    Code { op: p.op.asSlice().data(), x: p.x.asSlice().data(), y: p.y.asSlice().data(),
        rg: p.ranges.asSlice().data(), len: p.op.len }
}

// matches reports whether char or class instruction pc takes c.
fn matches(view Code k, int pc, int c) : bool unsafe {
    if k.op[pc] == OP_CHAR { return c >= k.x[pc] && c <= k.y[pc]; }
    let rg = mem.offset(k.rg, k.x[pc]);
    let n = k.y[pc];
    if n <= 8 {
        var j = 0;
        while j < n {
            if c < rg[2 * j] { return false; }
            if c <= rg[2 * j + 1] { return true; }
            j += 1;
        }
        return false;
    }
    var lo = 0;
    var hi = n;
    while lo < hi {
        let mid = (lo + hi) / 2;
        if c > rg[2 * mid + 1] {
            lo = mid + 1;
        } else if c < rg[2 * mid] {
            hi = mid;
        } else {
            return true;
        }
    }
    false
}

// holds evaluates assertion kind between prev and next (-1: the text's
// start or end).
fn holds(int kind, int prev, int next) : bool {
    if kind == AS_BOT { return prev < 0; }
    if kind == AS_EOT { return next < 0; }
    if kind == AS_BOL { return prev < 0 || prev == 10; }
    if kind == AS_EOL { return next < 0 || next == 10; }
    let w = (prev >= 0 && isWordChar(prev)) != (next >= 0 && isWordChar(next));
    kind == AS_WORD ? w : !w
}

fn charBefore(*u8 h, int i) : int unsafe { i > 0 ? decodeBefore(h, i) & 0xFFFFFFFF : -1 }
fn charAt(*u8 h, int i, int n) : int unsafe { i < n ? decodeAt(h, i, n) & 0xFFFFFFFF : -1 }

// ---------------------------------------------------------------- literal search

// byteRank guesses how common byte b is in text, to search for a rare one.
fn byteRank(int b) : int {
    if b == 32 || b == 101 || b == 116 || b == 97 || b == 111 || b == 105 || b == 110 { return 9; }
    if b >= 97 && b <= 122 { return 7; }
    if b >= 48 && b <= 57 { return 5; }
    if b >= 128 { return 6; }
    if b == 10 || b == 44 || b == 46 { return 5; }
    if b >= 65 && b <= 90 { return 3; }
    2
}

// Lit is a literal to search for, and which of its bytes to look for first.
struct Lit {
    str text;
    int rare = 0;
}

fn makeLit(str s) : Lit {
    var best = 0;
    var i = 1;
    while i < s.len {
        if byteRank(int(s.byteAt(i))) < byteRank(int(s.byteAt(best))) { best = i; }
        i += 1;
    }
    Lit { text: s, rare: best }
}

// findLit finds lit in h[from..n], returning its start or -1.
fn findLit(view Lit lit, *u8 h, int from, int n) : int unsafe {
    let m = lit.text.len;
    if m == 0 { return from; }
    let q = core.strData(lit.text);
    let rb = i32(q[lit.rare]);
    var i = from + lit.rare;
    while i + (m - lit.rare) <= n {
        let hit = cMemchr(mem.offset(h, i), rb, n - i);
        if mem.isNull(hit) { return -1; }
        let at = core.bitcast<int>(hit) - core.bitcast<int>(h);
        let s = at - lit.rare;
        if s + m <= n && (m == 1 || memcmp(mem.offset(h, s), q, m) == 0) { return s; }
        i = at + 1;
    }
    -1
}

// ---------------------------------------------------------------- lazy DFA

const F_WORD = 1;    // the previous character is a word character
const F_NL = 2;      // the previous character is \n
const F_START = 4;   // there is no previous character
const F_MATCH = 8;   // a match ended just before the character that led here
const DFA_STATES = 4096;
const DFA_TABLE = 1 << 21;

// A lazy DFA over one program: its states (ordered sets of NFA threads,
// plus the assertion context) and transitions are built as a search needs
// them and kept for later searches. Characters are mapped to classes that
// no instruction tells apart, so a transition row is short.
struct Dfa {
    bool longest = false;   // keep going past a match (the reverse search)
    int entry = 0;
    int mask = 0;           // the context flags the program's assertions read
    int eot = 0;            // the class of the end of the text
    int stride = 0;
    int maxStates = 0;
    List<int> bounds = [];  // code points where a class starts
    List<int> ascii = [];   // the class of each ASCII character
    List<int> reps = [];    // a code point of each class
    List<int> trans = [];   // state * stride + class: next state, -1 unknown, 0 dead
    List<int> kat = [];     // state s's threads are kpool[kat[s] .. kat[s] + klen[s]]
    List<int> klen = [];
    List<int> flags = [];
    List<int> kpool = [];
    Map<str, int> ids = Map<str, int>();
    List<int> starts = [];  // the start state for each context, or -1
    int bails = 0;
    List<int> seenD = [];
    List<int> seenS = [];
    List<int> stack = [];
    List<int> order = [];
    List<int> next = [];
}

fn makeDfa(view Prog p, int entry, bool longest) : Dfa {
    var d = Dfa { longest: longest, entry: entry };
    var bs = List<int>();
    var i = 0;
    while i < p.len() {
        if p.op[i] == OP_CHAR {
            ref bs.push(p.x[i]);
            ref bs.push(p.y[i] + 1);
        }
        i += 1;
    }
    i = 0;
    while i < p.ranges.len {
        ref bs.push(p.ranges[i]);
        ref bs.push(p.ranges[i + 1] + 1);
        i += 2;
    }
    if p.needWord {
        d.mask |= F_WORD;
        ref bs.append([48, 58, 65, 91, 95, 96, 97, 123]);
    }
    if p.needNl {
        d.mask |= F_NL;
        ref bs.append([10, 11]);
    }
    if p.needStart { d.mask |= F_START; }
    ref bs.push(INVALID);
    ref bs.sort();
    for b in bs {
        if b > 0 && (d.bounds.isEmpty() || d.bounds[d.bounds.len - 1] != b) { ref d.bounds.push(b); }
    }
    ref d.reps.push(0);
    for b in d.bounds { ref d.reps.push(b); }
    d.eot = d.reps.len;
    d.stride = d.eot + 1;
    d.maxStates = min(DFA_STATES, DFA_TABLE / d.stride);
    for c in 0..128 { ref d.ascii.push(d.classOf(c)); }
    for j in 0..p.len() {
        ref d.seenD.push(0);
        ref d.seenS.push(0);
    }
    ref d.reset();
    d
}

impl Dfa {
    fn classOf(view self, int c) : int {
        var lo = 0;
        var hi = self.bounds.len;
        while lo < hi {
            let mid = (lo + hi) / 2;
            if self.bounds[mid] <= c { lo = mid + 1; } else { hi = mid; }
        }
        lo
    }

    // reset forgets every state but the dead one.
    fn reset(ref self) {
        ref self.trans.clear();
        ref self.kat.clear();
        ref self.klen.clear();
        ref self.flags.clear();
        ref self.kpool.clear();
        ref self.ids.clear();
        ref self.starts.clear();
        for j in 0..8 { ref self.starts.push(-1); }
        ref self.kat.push(0);
        ref self.klen.push(0);
        ref self.flags.push(0);
        for j in 0..self.stride { ref self.trans.push(0); }
    }

    fn ctx(view self, int c) : int {
        if c < 0 { return F_START & self.mask; }
        ((isWordChar(c) ? F_WORD : 0) | (c == 10 ? F_NL : 0)) & self.mask
    }

    // intern returns the state of threads `next` with flags fl, adding it
    // if new, or -2 when the cache is full.
    fn intern(ref self, int fl) : int {
        var key = StrBuf.withCapacity(1 + 3 * self.next.len);
        ref key.writeByte(u8.wrap(fl));
        for pc in self.next {
            ref key.writeByte(u8.wrap(pc));
            ref key.writeByte(u8.wrap(pc >> 8));
            ref key.writeByte(u8.wrap(pc >> 16));
        }
        let k = ref key.take();
        let have = self.ids.get(k);
        if have != null { return have; }
        if self.flags.len >= self.maxStates { return -2; }
        let s = self.flags.len;
        ref self.kat.push(self.kpool.len);
        ref self.klen.push(self.next.len);
        ref self.flags.push(fl);
        ref self.kpool.append(self.next);
        for j in 0..self.stride { ref self.trans.push(-1); }
        ref self.ids.set(k, s);
        s
    }

    fn startState(ref self, int fl) : int {
        let have = self.starts[fl];
        if have >= 0 { return have; }
        ref self.next.clear();
        ref self.next.push(self.entry);
        let s = ref self.intern(fl);
        if s >= 0 { self.starts[fl] = s; }
        s
    }

    // compute fills in the transition of state s on class k: the threads
    // of s, followed through empty moves in priority order with the
    // context of s before and k after, then stepped over k.
    fn compute(ref self, view Code code, int s, int k) : int unsafe {
        let pf = self.flags[s];
        let prev = (pf & F_START) != 0 ? -1 : ((pf & F_NL) != 0 ? 10 : ((pf & F_WORD) != 0 ? 97 : 32));
        let nextC = k == self.eot ? -1 : self.reps[k];
        let sd = self.seenD.asSlice().data();
        let ss = self.seenS.asSlice().data();
        var seen = 0;
        ref self.order.clear();
        var matched = false;
        var cut = false;
        for t in 0..self.klen[s] {
            if cut { break; }
            ref self.stack.push(self.kpool[self.kat[s] + t]);
            while self.stack.len > 0 {
                let pc = ref self.stack.pop() ?? 0;
                let at = ss[pc];
                if at < seen && sd[at] == pc { continue; }
                ss[pc] = seen;
                sd[seen] = pc;
                seen += 1;
                let op = code.op[pc];
                if op == OP_CHAR || op == OP_CLASS {
                    ref self.order.push(pc);
                } else if op == OP_MATCH {
                    matched = true;
                    if !self.longest {
                        cut = true;
                        ref self.stack.clear();
                    }
                } else if op == OP_JMP {
                    ref self.stack.push(code.x[pc]);
                } else if op == OP_SPLIT {
                    ref self.stack.push(code.y[pc]);
                    ref self.stack.push(code.x[pc]);
                } else if op == OP_SAVE {
                    ref self.stack.push(pc + 1);
                } else if op == OP_ASSERT {
                    if holds(code.x[pc], prev, nextC) { ref self.stack.push(pc + 1); }
                }
            }
        }
        ref self.next.clear();
        if nextC >= 0 {
            for pc in self.order {
                if matches(code, pc, nextC) { ref self.next.push(pc + 1); }
            }
        }
        var t = 0;
        if self.next.len > 0 {
            t = ref self.intern((matched ? F_MATCH : 0) | self.ctx(nextC));
        } else if matched {
            t = ref self.intern(F_MATCH);
        }
        if t < 0 { return t; }
        self.trans[s * self.stride + k] = t;
        t
    }

    // forward runs from `from` toward the end of the text and returns where
    // the leftmost match ends (the first place any match ends when
    // earliest), -1 when there is none, or -2 when the cache filled up.
    fn forward(ref self, view Code code, *u8 h, int n, int from, bool earliest) : int unsafe {
        var s = ref self.startState(self.ctx(charBefore(h, from)));
        if s < 0 { return s; }
        var last = -1;
        var i = from;
        var tr = self.trans.asSlice().data();
        let asc = self.ascii.asSlice().data();
        while i < n {
            let b = int(h[i]);
            var k = 0;
            var w = 1;
            if b < 128 {
                k = asc[b];
            } else {
                let cw = decodeAt(h, i, n);
                k = self.classOf(cw & 0xFFFFFFFF);
                w = cw >> 32;
            }
            var t = tr[s * self.stride + k];
            if t < 0 {
                t = ref self.compute(code, s, k);
                if t < 0 { return t; }
                tr = self.trans.asSlice().data();
            }
            if t == 0 { return last; }
            if (self.flags[t] & F_MATCH) != 0 {
                last = i;
                if earliest { return last; }
            }
            s = t;
            i += w;
        }
        var t = tr[s * self.stride + self.eot];
        if t < 0 {
            t = ref self.compute(code, s, self.eot);
            if t < 0 { return t; }
        }
        if t > 0 && (self.flags[t] & F_MATCH) != 0 { last = n; }
        last
    }

    // backward runs a reversed program from end back to lo and returns the
    // smallest start of a match ending at end, -1, or -2 as forward does.
    fn backward(ref self, view Code code, *u8 h, int n, int end, int lo) : int unsafe {
        var s = ref self.startState(self.ctx(charAt(h, end, n)));
        if s < 0 { return s; }
        var last = -1;
        var i = end;
        var tr = self.trans.asSlice().data();
        let asc = self.ascii.asSlice().data();
        while i > lo {
            let b = int(h[i - 1]);
            var k = 0;
            var w = 1;
            if b < 128 {
                k = asc[b];
            } else {
                let cw = decodeBefore(h, i);
                k = self.classOf(cw & 0xFFFFFFFF);
                w = cw >> 32;
            }
            var t = tr[s * self.stride + k];
            if t < 0 {
                t = ref self.compute(code, s, k);
                if t < 0 { return t; }
                tr = self.trans.asSlice().data();
            }
            if t == 0 { return last; }
            if (self.flags[t] & F_MATCH) != 0 { last = i; }
            s = t;
            i -= w;
        }
        // at lo: the end of the text, or a character the match can't take
        let k = lo == 0 ? self.eot : self.classOf(decodeBefore(h, lo) & 0xFFFFFFFF);
        var t = tr[s * self.stride + k];
        if t < 0 {
            t = ref self.compute(code, s, k);
            if t < 0 { return t; }
        }
        if t > 0 && (self.flags[t] & F_MATCH) != 0 { last = lo; }
        last
    }
}

// ---------------------------------------------------------------- Pike VM

// One list of threads: a sparse set of instructions, each with its slots.
struct Threads {
    List<int> dense = [];
    List<int> sparse = [];
    List<int> slots = [];
    int len = 0;
}

fn makeThreads(int ninst, int nslot) : Threads {
    var t = Threads {};
    for j in 0..ninst {
        ref t.dense.push(0);
        ref t.sparse.push(0);
    }
    for j in 0..ninst * nslot { ref t.slots.push(-1); }
    t
}

// addThread follows pc0 through empty moves at pos, adding the threads
// that wait for a character (or match) to l with a copy of caps.
fn addThread(ref Threads l, ref List<int> stack, *int caps, view Code code, int pc0, int pos, int nslot, int prev, int next) unsafe {
    let dense = l.dense.asSlice().data();
    let sparse = l.sparse.asSlice().data();
    let slots = l.slots.asSlice().data();
    ref stack.push(pc0);
    while stack.len > 0 {
        let v = ref stack.pop() ?? 0;
        if v < 0 {
            caps[-v - 1] = ref stack.pop() ?? 0;
            continue;
        }
        var pc = v;
        loop {
            let at = sparse[pc];
            if at < l.len && dense[at] == pc { break; }
            sparse[pc] = l.len;
            dense[l.len] = pc;
            l.len += 1;
            let op = code.op[pc];
            if op == OP_JMP {
                pc = code.x[pc];
            } else if op == OP_SPLIT {
                ref stack.push(code.y[pc]);
                pc = code.x[pc];
            } else if op == OP_SAVE {
                let sl = code.x[pc];
                if sl < nslot {
                    ref stack.push(caps[sl]);
                    ref stack.push(-sl - 1);
                    caps[sl] = pos;
                }
                pc += 1;
            } else if op == OP_ASSERT {
                if !holds(code.x[pc], prev, next) { break; }
                pc += 1;
            } else {
                let row = mem.offset(slots, pc * nslot);
                for j in 0..nslot { row[j] = caps[j]; }
                break;
            }
        }
    }
}

struct Pike {
    int nslot = -1;
    Threads cur = Threads {};
    Threads nxt = Threads {};
    List<int> stack = [];
    List<int> caps = [];
}

impl Pike {
    fn prepare(ref self, int ninst, int nslot) {
        if self.nslot >= nslot && self.cur.dense.len == ninst { return; }
        self.nslot = nslot;
        self.cur = makeThreads(ninst, nslot);
        self.nxt = makeThreads(ninst, nslot);
        ref self.caps.clear();
        for j in 0..nslot { ref self.caps.push(-1); }
    }

    // search runs the program from `from`, taking characters before end,
    // and reports whether it matched, with the leftmost-first match's slots
    // in out. anchored: only matches starting at from. earliest: stop at
    // the first match found (slots are then not meaningful).
    fn search(ref self, view Prog prog, view Lit? pre, *u8 h, int n, int from, int end, bool anchored, bool earliest, int nslot, ref List<int> out) : bool unsafe {
        let code = codeOf(prog);
        ref self.prepare(code.len, max(nslot, 1));
        self.cur.len = 0;
        self.nxt.len = 0;
        let caps = self.caps.asSlice().data();
        var matched = false;
        var at = from;
        var prev = charBefore(h, from);
        loop {
            if self.cur.len == 0 {
                if matched || (anchored && at > from) { break; }
                if pre != null && !anchored {
                    let p = findLit(pre, h, at, end);
                    if p < 0 { break; }
                    if p > at {
                        at = p;
                        prev = charBefore(h, at);
                    }
                }
            }
            var c = -1;
            var w = 0;
            if at < n {
                let cw = decodeAt(h, at, n);
                c = cw & 0xFFFFFFFF;
                w = cw >> 32;
            }
            if !matched && (!anchored || at == from) {
                for j in 0..nslot { caps[j] = -1; }
                addThread(ref self.cur, ref self.stack, caps, code, prog.start, at, nslot, prev, c);
            }
            let after = at + w < n ? charAt(h, at + w, n) : -1;
            self.nxt.len = 0;
            let dense = self.cur.dense.asSlice().data();
            let slots = self.cur.slots.asSlice().data();
            var j = 0;
            while j < self.cur.len {
                let pc = dense[j];
                j += 1;
                let op = code.op[pc];
                if op == OP_MATCH {
                    matched = true;
                    let row = mem.offset(slots, pc * nslot);
                    for q in 0..nslot { out[q] = row[q]; }
                    if earliest { return true; }
                    break;
                }
                if (op == OP_CHAR || op == OP_CLASS) && at < end && matches(code, pc, c) {
                    let row = mem.offset(slots, pc * nslot);
                    for q in 0..nslot { caps[q] = row[q]; }
                    addThread(ref self.nxt, ref self.stack, caps, code, pc + 1, at + w, nslot, c, after);
                }
            }
            swap(ref self.cur, ref self.nxt);
            if at >= end { break; }
            prev = c;
            at += w;
        }
        matched
    }
}

// ---------------------------------------------------------------- backtracker

const BACKTRACK_BITS = 1 << 18;

// backtrack runs the program anchored at from, taking characters before
// end, depth first in priority order. Each (instruction, position) pair is
// tried once, so it is linear too; it is used when the pairs fit in
// BACKTRACK_BITS bits, where it beats the Pike VM.
fn backtrack(ref List<int> visited, ref List<int> stack, ref List<int> caps, view Prog prog, *u8 h, int n, int from, int end, int nslot, ref List<int> out) : bool unsafe {
    let code = codeOf(prog);
    let width = end - from + 1;
    let words = (code.len * width + 63) / 64;
    ref visited.clear();
    for j in 0..words { ref visited.push(0); }
    ref caps.clear();
    for j in 0..nslot { ref caps.push(-1); }
    let vis = visited.asSlice().data();
    let cp = caps.asSlice().data();
    ref stack.clear();
    ref stack.push(from);
    ref stack.push(prog.start);
    while stack.len > 0 {
        let v = ref stack.pop() ?? 0;
        if v < 0 {
            cp[-v - 1] = ref stack.pop() ?? 0;
            continue;
        }
        var pc = v;
        var pos = ref stack.pop() ?? 0;
        loop {
            let key = pc * width + pos - from;
            let bit = 1 << (key & 63);
            if (vis[key >> 6] & bit) != 0 { break; }
            vis[key >> 6] |= bit;
            let op = code.op[pc];
            if op == OP_CHAR || op == OP_CLASS {
                if pos >= end { break; }
                let cw = decodeAt(h, pos, n);
                if !matches(code, pc, cw & 0xFFFFFFFF) { break; }
                pc += 1;
                pos += cw >> 32;
            } else if op == OP_MATCH {
                for q in 0..nslot { out[q] = cp[q]; }
                return true;
            } else if op == OP_JMP {
                pc = code.x[pc];
            } else if op == OP_SPLIT {
                ref stack.push(pos);
                ref stack.push(code.y[pc]);
                pc = code.x[pc];
            } else if op == OP_SAVE {
                let sl = code.x[pc];
                if sl < nslot {
                    ref stack.push(cp[sl]);
                    ref stack.push(-sl - 1);
                    cp[sl] = pos;
                }
                pc += 1;
            } else {
                if !holds(code.x[pc], charBefore(h, pos), charAt(h, pos, n)) { break; }
                pc += 1;
            }
        }
    }
    false
}

// ---------------------------------------------------------------- Regex

struct Inner {
    str pattern;
    Prog fwd;
    Prog rev;
    int ncap;
    List<str> names;
    Lit? pre = null;        // every match starts with this
    Lit? req = null;        // every match contains this
    bool literal = false;   // the pattern is the literal pre, and has no groups
    bool anchored = false;  // every match starts at \A
    // search state, kept between searches (Regex methods reach it through a
    // pointer, as it is a cache: no search changes what the Regex matches)
    Dfa dfaF;
    Dfa dfaR;
    bool dfaOff = false;
    Pike pike = Pike {};
    List<int> visited = [];
    List<int> stack = [];
    List<int> caps = [];
    List<int> slots = [];
}

// Regex is a compiled pattern. Copies share the compiled program and its
// search caches; use one copy per thread (fresh() makes an independent one).
struct Regex {
    priv Shared<Inner> inner;

    fn format(view self, ref StrBuf b, str spec) { ref b.write(self.inner.pattern); }
}

// Match is where a pattern matched: bytes [start, end) of the text.
struct Match {
    priv str hay;
    int start;
    int end;

    fn text(view self) : str { self.hay.sub(self.start, self.end) }
    fn len(view self) : int { self.end - self.start }
    fn isEmpty(view self) : bool { self.end == self.start }
    fn format(view self, ref StrBuf b, str spec) { ref b.write(self.text()); }
}

// Captures holds the groups of one match. Group 0 is the whole match.
struct Captures {
    priv str hay;
    priv List<int> slots;
    priv Shared<Inner> re;

    // len is the number of groups, group 0 included.
    fn len(view self) : int { self.slots.len / 2 }

    // get is group i's match, or null when the group did not take part.
    fn get(view self, int i) : Match? {
        if i < 0 || 2 * i + 1 >= self.slots.len { return null; }
        let s = self.slots[2 * i];
        if s < 0 { return null; }
        Match { hay: self.hay, start: s, end: self.slots[2 * i + 1] }
    }

    // name is the named group's match, or null.
    fn name(view self, view str name) : Match? {
        if name.isEmpty() { return null; }
        let i = self.re.names.indexOf(name);
        if i == null { return null; }
        self.get(i)
    }

    // text is group i's text, or "" when it did not take part.
    fn text(view self, int i) : str {
        let m = self.get(i);
        m != null ? m.text() : ""
    }

    // start is where group i starts, or -1.
    fn start(view self, int i) : int { i >= 0 && 2 * i < self.slots.len ? self.slots[2 * i] : -1 }
    // end is where group i ends, or -1.
    fn end(view self, int i) : int { i >= 0 && 2 * i + 1 < self.slots.len ? self.slots[2 * i + 1] : -1 }

    // format writes the groups' texts as a list, - for those that took no part.
    fn format(view self, ref StrBuf b, str spec) {
        ref b.writeByte(91);
        for i in 0..self.len() {
            if i > 0 { ref b.write(", "); }
            let m = self.get(i);
            if m != null { core.fmtQuoted(ref b, m.text(), spec); } else { ref b.write("-"); }
        }
        ref b.writeByte(93);
    }

    // expand appends template with $n, ${n} and ${name} replaced by groups.
    fn expand(view self, view str template, ref StrBuf b) { expandInto(self, template, ref b); }
}

// compile parses pattern and builds its programs.
fn compile(str pattern) : Regex ! RegexError unsafe {
    var ps = Parser { p: core.strData(pattern), n: pattern.len };
    let root = ref ps.parseAlt()?;
    if ps.i < ps.n { return syntax(ps.i, "unmatched )"); }

    var fwd = Prog {};
    // .*? in front for unanchored searches
    ref fwd.emit(OP_SPLIT, 3, 1);
    ref fwd.emit(OP_CHAR, 0, INVALID);
    ref fwd.emit(OP_JMP, 0, 0);
    fwd.startU = 0;
    fwd.start = ref fwd.emit(OP_SAVE, 0, 0);
    ref fwd.compile(ps, root, false);
    ref fwd.emit(OP_SAVE, 1, 0);
    ref fwd.emit(OP_MATCH, 0, 0);
    if fwd.tooBig { return RegexError.TooBig(fwd.len()); }

    var rev = Prog {};
    ref rev.compile(ps, root, true);
    ref rev.emit(OP_MATCH, 0, 0);
    if rev.tooBig { return RegexError.TooBig(rev.len()); }

    let anchored = ps.anchored(root);
    var pb = StrBuf.new();
    let whole = ps.prefix(root, ref pb);
    let pre = ref pb.take();
    var lb = StrBuf.new();
    let literal = ps.literal(root, ref lb) && ps.ncap == 1 && !ps.hasAssert() && pre.len > 0;
    let req = pre.isEmpty() ? ps.required(root) : "";

    let dfaF = makeDfa(fwd, anchored ? fwd.start : fwd.startU, false);
    let dfaR = makeDfa(rev, rev.start, true);
    var inner = Inner {
        pattern: pattern, fwd: fwd, rev: rev, ncap: ps.ncap, names: ps.names,
        pre: pre.isEmpty() ? null : makeLit(pre),
        req: req.isEmpty() ? null : makeLit(req),
        literal: literal && whole, anchored: anchored, dfaF: dfaF, dfaR: dfaR,
    };
    for j in 0..2 * ps.ncap { ref inner.slots.push(-1); }
    Regex { inner: Shared<Inner>.new(inner) }
}

// escape returns s with every regex metacharacter backslashed, so that it
// matches itself.
fn escape(view str s) : str {
    var b = StrBuf.withCapacity(s.len);
    for i in 0..s.len {
        let c = s.byteAt(i);
        if c == 92 || c == 46 || c == 43 || c == 42 || c == 63 || c == 40 || c == 41 || c == 124 ||
            c == 91 || c == 93 || c == 123 || c == 125 || c == 94 || c == 36 || c == 35 || c == 45 {
            ref b.writeByte(92);
        }
        ref b.writeByte(c);
    }
    ref b.take()
}

impl Regex {
    // pattern is the source the regex was compiled from.
    fn pattern(view self) : str { self.inner.pattern }

    // groupCount is the number of capture groups, not counting group 0.
    fn groupCount(view self) : int { self.inner.ncap - 1 }

    // groupNames lists each group's name ("" for unnamed ones), group 0 first.
    fn groupNames(view self) : List<str> { self.inner.names }

    // groupIndex is the number of the group called name, or null.
    fn groupIndex(view self, view str name) : int? {
        if name.isEmpty() { return null; }
        self.inner.names.indexOf(name)
    }

    // fresh is an independent copy, with caches of its own (for another thread).
    fn fresh(view self) : Regex { compile(self.inner.pattern).unwrap() }

    // span finds the leftmost match at or after from: its start, with its
    // end in st.slots[1]; -1 when there is none.
    priv fn span(view self, *Inner st, *u8 h, int n, int from, bool earliest) : int unsafe {
        let r = st;
        if from < 0 || from > n { return -1; }
        if r[0].literal {
            let pre = self.inner.pre ?? makeLit("");
            let s = findLit(pre, h, from, n);
            if s < 0 { return -1; }
            r[0].slots[0] = s;
            r[0].slots[1] = s + pre.text.len;
            return s;
        }
        let req = self.inner.req;
        if req != null && findLit(req, h, from, n) < 0 { return -1; }
        var start = from;
        let pre = self.inner.pre;
        if pre != null && !self.inner.anchored {
            start = findLit(pre, h, from, n);
            if start < 0 { return -1; }
        }
        if !r[0].dfaOff {
            let fc = codeOf(self.inner.fwd);
            let e = ref r[0].dfaF.forward(fc, h, n, start, earliest);
            if e == -1 { return -1; }
            if e >= 0 {
                if earliest {
                    r[0].slots[1] = e;
                    return e;
                }
                let rc = codeOf(self.inner.rev);
                let s = ref r[0].dfaR.backward(rc, h, n, e, start);
                if s >= 0 {
                    r[0].slots[0] = s;
                    r[0].slots[1] = e;
                    return s;
                }
                ref r[0].dfaR.reset();
                r[0].dfaR.bails += 1;
                if r[0].dfaR.bails > 3 { r[0].dfaOff = true; }
            } else {
                ref r[0].dfaF.reset();
                r[0].dfaF.bails += 1;
                if r[0].dfaF.bails > 3 { r[0].dfaOff = true; }
            }
        }
        if !ref r[0].pike.search(self.inner.fwd, pre, h, n, start, n, self.inner.anchored, earliest, 2, ref r[0].slots) {
            return -1;
        }
        r[0].slots[0]
    }

    // groups fills st.slots with every group of the leftmost match at or
    // after from, and reports whether there was one.
    priv fn groups(view self, *Inner st, *u8 h, int n, int from) : bool unsafe {
        let r = st;
        let ns = 2 * self.inner.ncap;
        let s = self.span(st, h, n, from, false);
        if s < 0 { return false; }
        if ns == 2 { return true; }
        let e = r[0].slots[1];
        if self.inner.fwd.len() * (e - s + 1) <= BACKTRACK_BITS {
            return backtrack(ref r[0].visited, ref r[0].stack, ref r[0].caps, self.inner.fwd, h, n, s, e, ns, ref r[0].slots);
        }
        ref r[0].pike.search(self.inner.fwd, null, h, n, s, e, true, false, ns, ref r[0].slots)
    }

    // isMatch reports whether the pattern matches anywhere in hay.
    fn isMatch(view self, view str hay) : bool unsafe {
        let st = self.inner.deref();
        self.span(st, core.strData(hay), hay.len, 0, true) >= 0
    }

    // find is the leftmost match in hay, or null.
    fn find(view self, view str hay) : Match? { self.findAt(hay, 0) }

    // findAt is the leftmost match starting at or after byte from.
    fn findAt(view self, view str hay, int from) : Match? unsafe {
        let st = self.inner.deref();
        let s = self.span(st, core.strData(hay), hay.len, from, false);
        if s < 0 { return null; }
        Match { hay: hay, start: s, end: st[0].slots[1] }
    }

    // findAll iterates over the matches in hay that don't overlap, left to
    // right. An empty match right after the previous match is skipped.
    fn findAll(view self, view str hay) : Matches { Matches { re: self, hay: hay } }

    // captures is the leftmost match's groups, or null.
    fn captures(view self, view str hay) : Captures? { self.capturesAt(hay, 0) }

    // capturesAt is captures for the leftmost match at or after byte from.
    fn capturesAt(view self, view str hay, int from) : Captures? unsafe {
        let st = self.inner.deref();
        if !self.groups(st, core.strData(hay), hay.len, from) { return null; }
        var sl = List<int>.withCapacity(2 * self.inner.ncap);
        for j in 0..2 * self.inner.ncap { ref sl.push(st[0].slots[j]); }
        Captures { hay: hay, slots: sl, re: self.inner }
    }

    // capturesAll iterates over the groups of every match findAll gives.
    fn capturesAll(view self, view str hay) : CapturesIter { CapturesIter { re: self, hay: hay } }

    // replace replaces the leftmost match with template, where $1, ${1},
    // ${name} and $name stand for groups and $$ for $.
    fn replace(view self, view str hay, view str template) : str { self.replaceN(hay, template, 1) }

    // replaceAll replaces every match findAll gives.
    fn replaceAll(view self, view str hay, view str template) : str { self.replaceN(hay, template, -1) }

    // replaceN replaces the first limit matches (all when limit < 0).
    fn replaceN(view self, view str hay, view str template, int limit) : str {
        var b = StrBuf.new();
        var last = 0;
        var count = 0;
        if template.find("$") == null {
            for m in self.findAll(hay) {
                if limit >= 0 && count >= limit { break; }
                ref b.write(hay.sub(last, m.start));
                ref b.write(template);
                last = m.end;
                count += 1;
            }
        } else {
            for c in self.capturesAll(hay) {
                if limit >= 0 && count >= limit { break; }
                ref b.write(hay.sub(last, c.start(0)));
                expandInto(c, template, ref b);
                last = c.end(0);
                count += 1;
            }
        }
        if count == 0 { return hay; }
        ref b.write(hay.sub(last, hay.len));
        ref b.take()
    }

    // replaceAllWith replaces every match with what f returns for its groups.
    fn replaceAllWith(view self, view str hay, fn(view Captures) : str f) : str {
        var b = StrBuf.new();
        var last = 0;
        var any = false;
        for c in self.capturesAll(hay) {
            ref b.write(hay.sub(last, c.start(0)));
            ref b.write(f(c));
            last = c.end(0);
            any = true;
        }
        if !any { return hay; }
        ref b.write(hay.sub(last, hay.len));
        ref b.take()
    }

    // split cuts hay at every match and returns the pieces between them.
    fn split(view self, view str hay) : List<str> { self.splitN(hay, -1) }

    // splitN is split into at most limit pieces (all when limit < 0); the
    // last piece holds the rest of hay.
    fn splitN(view self, view str hay, int limit) : List<str> {
        var out = List<str>();
        if limit == 0 { return out; }
        var last = 0;
        for m in self.findAll(hay) {
            if limit > 0 && out.len == limit - 1 { break; }
            ref out.push(hay.sub(last, m.start));
            last = m.end;
        }
        ref out.push(hay.sub(last, hay.len));
        out
    }
}

// expandInto appends template to b with group references replaced.
fn expandInto(view Captures c, view str t, ref StrBuf b) {
    var i = 0;
    let n = t.len;
    while i < n {
        let ch = t.byteAt(i);
        if ch != 36 || i + 1 >= n {
            ref b.writeByte(ch);
            i += 1;
            continue;
        }
        let nx = int(t.byteAt(i + 1));
        if nx == 36 {
            ref b.writeByte(36);
            i += 2;
            continue;
        }
        var name = "";
        if nx == 123 {
            let close = t.find("}", i + 2);
            if close == null {
                ref b.writeByte(ch);
                i += 1;
                continue;
            }
            name = t.sub(i + 2, close);
            i = close + 1;
        } else if isWordChar(nx) {
            var j = i + 1;
            if nx >= 48 && nx <= 57 {
                while j < n && t.byteAt(j) >= 48 && t.byteAt(j) <= 57 { j += 1; }
            } else {
                while j < n && isWordChar(int(t.byteAt(j))) { j += 1; }
            }
            name = t.sub(i + 1, j);
            i = j;
        } else {
            ref b.writeByte(ch);
            i += 1;
            continue;
        }
        if name.isEmpty() { continue; }
        let num = name.parseInt();
        let isNum = name.byteAt(0) >= 48 && name.byteAt(0) <= 57;
        let m = isNum ? c.get(num.or(-1)) : c.name(name);
        if m != null { ref b.write(m.text()); }
    }
}

// charWidth is the width of the character at i, 1 at the end of s.
fn charWidth(view str s, int i) : int unsafe {
    if i >= s.len { return 1; }
    decodeAt(core.strData(s), i, s.len) >> 32
}

// Matches iterates over a text's matches (Regex.findAll).
struct Matches {
    priv Regex re;
    priv str hay;
    priv int pos = 0;
    priv int lastEnd = -1;

    fn next(ref self) : Match? {
        loop {
            if self.pos > self.hay.len { return null; }
            let m = self.re.findAt(self.hay, self.pos);
            if m == null {
                self.pos = self.hay.len + 1;
                return null;
            }
            // an empty match is not taken where the last match ended, and
            // the next search starts a character past it
            let empty = m.start == m.end;
            self.pos = empty ? m.end + charWidth(self.hay, m.end) : m.end;
            if empty && m.end == self.lastEnd { continue; }
            self.lastEnd = m.end;
            return m;
        }
    }
}

// CapturesIter iterates over the groups of a text's matches (Regex.capturesAll).
struct CapturesIter {
    priv Regex re;
    priv str hay;
    priv int pos = 0;
    priv int lastEnd = -1;

    fn next(ref self) : Captures? {
        loop {
            if self.pos > self.hay.len { return null; }
            let c = self.re.capturesAt(self.hay, self.pos);
            if c == null {
                self.pos = self.hay.len + 1;
                return null;
            }
            let s = c.start(0);
            let e = c.end(0);
            self.pos = s == e ? e + charWidth(self.hay, e) : e;
            if s == e && e == self.lastEnd { continue; }
            self.lastEnd = e;
            return c;
        }
    }
}
