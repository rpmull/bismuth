// ast: the syntax tree, stored as parallel lists indexed by node id.
// Each node has a kind, four integer slots (a..d), a string, a source
// position (file * 2^32 + offset) and an optional list of children.

import util;

const N_INT = 1;
const N_STR = 2;
const N_INTERP = 3;
const N_BOOL = 4;
const N_NAME = 5;
const N_SELF = 6;
const N_FIELD = 7;
const N_INDEX = 8;
const N_CALL = 9;
const N_REF = 10;
const N_BINARY = 11;
const N_UNARY = 12;
const N_STRUCTLIT = 13;
const N_FIELDINIT = 14;
const N_NEWLIST = 15;
const N_IF = 16;
const N_MATCH = 17;
const N_ARM = 18;
const N_PWILD = 19;
const N_PINT = 20;
const N_PSTR = 21;
const N_PNAME = 22;
const N_BLOCK = 23;
const N_TNAME = 24;
const N_TLIST = 25;
const N_LET = 26;
const N_ASSIGN = 27;
const N_EXPRSTMT = 28;
const N_WHILE = 29;
const N_FORRANGE = 30;
const N_FORIN = 31;
const N_BREAK = 32;
const N_CONTINUE = 33;
const N_RETURN = 34;
const N_FN = 35;
const N_PARAM = 36;
const N_STRUCT = 37;
const N_FIELDDECL = 38;
const N_IMPL = 39;
const N_ENUM = 40;
const N_VARIANT = 41;
const N_CONST = 42;
const N_IMPORT = 43;
const N_MODULE = 44;
const N_PRANGE = 45;
const N_TICK = 46;
const N_LISTLIT = 47;
const N_FLOAT = 48;
const N_CHAR = 49;
const N_NULL = 50;
const N_TRY = 51;
const N_UNWRAP = 52;
const N_TERNARY = 53;
const N_RANGE = 54;
const N_LAMBDA = 55;
const N_ENUMSHORT = 56;
const N_TUPLE = 57;
const N_PAREN = 58;
const N_UNSAFE = 59;
const N_AWAIT = 60;
const N_SPAWN = 61;
const N_SIZEOF = 62;
const N_OFFSETOF = 63;
const N_ALIGNOF = 64;
const N_TYPETEST = 65;
const N_TYPEEXPR = 66;
const N_NAMEDARG = 67;
const N_FMT = 68;
const N_DEFER = 69;
const N_ASSERT = 70;
const N_PNULL = 71;
const N_PLIT = 72;
const N_TNULL = 73;
const N_TRESULT = 74;
const N_TPTR = 75;
const N_TTUPLE = 76;
const N_TFN = 77;
const N_TPARAM = 78;
const N_TARRAY = 79;
const N_TYPEPARAM = 80;
const N_ATTR = 81;
const N_TYPEDECL = 82;
const N_FORITER = 83;
const N_REDUCE = 84;
const N_ERROR = 85;
// N_PLACE is made by lowering only: an expression whose value is at the IR
// address a (Go's placeExpr); its type is its annotation.
const N_PLACE = 86;
// N_REPEATLIT is [value; count], a fixed array of count copies of value: a value, b count.
const N_REPEATLIT = 87;
// N_LABELED is `name:` before a statement (s the name): a = the loop or
// block that break name and continue name leave or repeat, or -1 for a
// plain mark that goto name jumps forward to.
const N_LABELED = 88;
// N_GOTO is `goto name;` (s the name). N_BREAK and N_CONTINUE keep a label
// they name in s too.
const N_GOTO = 89;

// Node fields beyond kind, a..d, s, pos and the child list:
//   e     a further slot (type parameters, guards, iterator lists)
//   f     flags (FN_*, ST_*, FOR_*, and 1 for ?. members, new T {}, ref-marked calls)
//   s2    a second string (index names, C names, aliases, endianness)
//   list2 a second child list (type arguments, attributes, reduce clauses)
//
// Declarations:
//   N_FN       s name, list params, a result type, b body (-1 extern), c receiver
//              mode, d last node id, e N_TYPEPARAM list holder (-1), list2 attributes
//   N_PARAM    s name, a type, b mode, c default, list2 attributes
//   N_STRUCT   s name, list members, a base type, e type params, s2 endianness, list2 attributes
//   N_FIELDDECL s name, a type, b default, c @align, d @pad, list2 attributes
//   N_ENUM     s name, list variants, e type params, list2 attributes
//   N_VARIANT  s name, list fields (N_PARAM), a from-type, list2 attributes
//   N_IMPL     s target's name, a target type, e type params, list fns
//   N_TYPEDECL s name, a type, b low, c high, d inclusive, f 1 distinct, list2 attributes
//   N_IMPORT   s path, s2 alias, f 1 for import c (a header N_STR, list links)
//   N_TYPEPARAM s name, list bounds (N_NAME)
// Types: N_TNAME s dotted name, list2 type arguments; N_TLIST a element;
//   N_TNULL a; N_TRESULT a ok, b err; N_TPTR a; N_TTUPLE list; N_TFN list
//   N_TPARAM (a type, b mode), a result, f FT_*; N_TARRAY a length, b element.
// Expressions: N_INT a value (wrapped), s suffix, s2 text; N_FLOAT s text; N_CHAR a
//   code point; N_CALL a callee, list args, list2 type arguments, f 1 ref-marked;
//   N_NAMEDARG s name, a value; N_FMT a value, s spec; N_INDEX a, b first index (list:
//   all indices, b included); N_LAMBDA list params, a body; N_TYPETEST a value, b type,
//   c 1 for as; N_TYPEEXPR a type; N_RANGE a lo, b hi, c inclusive.
// Statements: N_FORRANGE and N_FORIN take s2 an index name, f FOR_*, list more
//   iterators (N_FORITER s, a), list2 reduce clauses (N_REDUCE a op, s, b init)
//   and options (N_FIELDINIT); N_LET with f 1 destructures into list (N_NAME);
//   N_DEFER a statement; N_ASSERT a cond, b message, f 1 comptime.

const FN_ASYNC = 1;
const FN_UNSAFE = 2;
const FN_EXPORTC = 4;
const FN_EXTERNC = 8;
const FN_VIRTUAL = 16;
const FN_VARIADIC = 32;
const FN_PRIV = 64;
const FN_TEST = 128;
const FN_HOT = 256;
const FN_INSTRUCT = 512;

const ST_PACKED = 1;
const FD_PRIV = 1;

const FOR_REF = 1;
const FOR_AWAIT = 2;
const FOR_PARALLEL = 4;

const FT_C = 1;
const FT_VARIADIC = 2;
const FT_COM = 4;

// receiver and parameter modes
const M_VALUE = 0;
const M_REF = 1;
const M_VIEW = 2;
const M_NONE = -1;

struct Ast {
    List<int> kind;
    List<int> a;
    List<int> b;
    List<int> c;
    // d, e, s2 and list2 (lstart2, lcount2) are set on few nodes
    util.SparseInts d;
    util.SparseInts e;
    List<int> f;
    List<str> s;
    util.SparseStrs s2;
    List<int> pos;
    List<int> lstart;
    List<int> lcount;
    util.SparseInts lstart2;
    util.SparseInts lcount2;
    List<int> kids;
    List<str> fileNames;
    List<str> fileSrcs;
    List<List<int>> lineStarts;   // per file: the offset each line starts at
}

fn newAst() : Ast {
    Ast {
        kind: List<int>(), a: List<int>(), b: List<int>(), c: List<int>(), d: util.SparseInts.new(-1), e: util.SparseInts.new(-1), f: List<int>(),
        s: List<str>(), s2: util.SparseStrs.new(), pos: List<int>(), lstart: List<int>(), lcount: List<int>(),
        lstart2: util.SparseInts.new(0), lcount2: util.SparseInts.new(0), kids: List<int>(),
        fileNames: List<str>(), fileSrcs: List<str>(), lineStarts: List<List<int>>(),
    }
}

impl Ast {
    fn node(ref self, int kind, int pos) : int {
        let id = self.kind.len();
        ref self.kind.push(kind);
        ref self.a.push(-1);
        ref self.b.push(-1);
        ref self.c.push(-1);
        ref self.f.push(0);
        ref self.s.push("");
        ref self.pos.push(pos);
        ref self.lstart.push(0);
        ref self.lcount.push(0);
        id
    }

    fn setList2(ref self, int n, view List<int> items) {
        ref self.lstart2.set(n, self.kids.len());
        ref self.lcount2.set(n, items.len());
        for x in items { ref self.kids.push(x); }
    }

    fn kid2(view self, int n, int i) : int { self.kids[self.lstart2.get(n) + i] }
    fn count2(view self, int n) : int { self.lcount2.get(n) }

    fn setList(ref self, int n, view List<int> items) {
        self.lstart[n] = self.kids.len();
        self.lcount[n] = items.len();
        for x in items { ref self.kids.push(x); }
    }

    fn kid(view self, int n, int i) : int { self.kids[self.lstart[n] + i] }
    fn count(view self, int n) : int { self.lcount[n] }

    // addFile registers a source file and its line starts; it returns the
    // file's index.
    fn addFile(ref self, str name, str src) : int {
        let f = self.fileNames.len();
        ref self.fileNames.push(name);
        var starts = List<int>();
        ref starts.push(0);
        let n = src.len();
        var i = 0;
        while i < n {
            if src.byteAt(i) == 10 { ref starts.push(i + 1); }
            i += 1;
        }
        ref self.fileSrcs.push(src);
        ref self.lineStarts.push(starts);
        f
    }

    // lineAt is the line (from 1) of byte offset off in file f.
    fn lineAt(view self, int f, int off) : int {
        if off >= REL_POS { return (off - REL_POS) / 65536 + 1; }
        if off >= VIRTUAL_POS { return 1; }
        lineIndex(self.lineStarts[f], clampOff(off, self.fileSrcs[f].len())) + 1
    }

    // colAt is the column (in bytes, from 1) of byte offset off in file f.
    fn colAt(view self, int f, int off) : int {
        if off >= REL_POS { return (off - REL_POS) % 65536 + 1; }
        if off >= VIRTUAL_POS { return off - VIRTUAL_POS + 1; }
        let o = clampOff(off, self.fileSrcs[f].len());
        o - self.lineStarts[f][lineIndex(self.lineStarts[f], o)] + 1
    }

    // where renders a node's position as "file:line:col".
    fn where(view self, int n) : str {
        let p = self.pos[n];
        let f = p / 4294967296;
        let off = p % 4294967296;
        "{self.fileNames[f]}:{self.lineAt(f, off)}:{self.colAt(f, off)}"
    }
}

// VIRTUAL_POS marks an offset that stands for line 1, column off - VIRTUAL_POS
// + 1 whatever the file holds (see the parser's nested interpolations).
const VIRTUAL_POS = 2147483648;
// REL_POS marks an offset that stands for line 1 + (off - REL_POS) / 65536,
// column 1 + (off - REL_POS) % 65536: a position relative to an
// interpolation's text, where Go reports the lexing errors inside one.
const REL_POS = 3221225472;

fn lineColOf(view str src, int off) : str {
    if off >= REL_POS { return "{(off - REL_POS) / 65536 + 1}:{(off - REL_POS) % 65536 + 1}"; }
    if off >= VIRTUAL_POS { return "1:{off - VIRTUAL_POS + 1}"; }
    var line = 1;
    var col = 1;
    var i = 0;
    while i < off && i < src.len() {
        if src.byteAt(i) == 10 {
            line += 1;
            col = 1;
        } else {
            col += 1;
        }
        i += 1;
    }
    "{line}:{col}"
}

fn clampOff(int off, int n) : int { if off < 0 { 0 } else if off > n { n } else { off } }

// lineIndex is the index of the last line start <= o.
fn lineIndex(view List<int> starts, int o) : int {
    var lo = 0;
    var hi = starts.len() - 1;
    while lo < hi {
        let mid = (lo + hi + 1) / 2;
        if starts[mid] <= o { lo = mid; } else { hi = mid - 1; }
    }
    lo
}
