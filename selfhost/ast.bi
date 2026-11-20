// ast: the syntax tree, stored as parallel lists indexed by node id.
// Each node has a kind, four integer slots (a..d), a string, a source
// position (file * 2^32 + offset) and an optional list of children.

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
    List<int> d;
    List<str> s;
    List<int> pos;
    List<int> lstart;
    List<int> lcount;
    List<int> kids;
    List<str> fileNames;
    List<str> fileSrcs;
}

fn newAst() : Ast {
    Ast {
        kind: List<int>(), a: List<int>(), b: List<int>(), c: List<int>(), d: List<int>(),
        s: List<str>(), pos: List<int>(), lstart: List<int>(), lcount: List<int>(), kids: List<int>(),
        fileNames: List<str>(), fileSrcs: List<str>(),
    }
}

impl Ast {
    fn node(ref self, int kind, int pos) : int {
        let id = self.kind.len();
        ref self.kind.push(kind);
        ref self.a.push(-1);
        ref self.b.push(-1);
        ref self.c.push(-1);
        ref self.d.push(-1);
        ref self.s.push("");
        ref self.pos.push(pos);
        ref self.lstart.push(0);
        ref self.lcount.push(0);
        id
    }

    fn setList(ref self, int n, view List<int> items) {
        self.lstart[n] = self.kids.len();
        self.lcount[n] = items.len();
        for x in items { ref self.kids.push(x); }
    }

    fn kid(view self, int n, int i) : int { self.kids[self.lstart[n] + i] }
    fn count(view self, int n) : int { self.lcount[n] }

    // where renders a node's position as "file:line:col".
    fn where(view self, int n) : str {
        let p = self.pos[n];
        let f = p / 4294967296;
        let off = p % 4294967296;
        "{self.fileNames[f]}:{lineColOf(self.fileSrcs[f], off)}"
    }
}

fn lineColOf(view str src, int off) : str {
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
