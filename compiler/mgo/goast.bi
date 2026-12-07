// mgo.goast: the Go syntax tree, as a node arena. A node's kids are indexes
// into the arena; -1 stands for an absent optional part.

// expressions
const E_IDENT = 1;
const E_INT = 2;
const E_FLOAT = 3;
const E_STR = 4;
const E_CHAR = 5;
const E_BINARY = 6;
const E_UNARY = 7;
const E_CALL = 8;
const E_SEL = 9;
const E_INDEX = 10;
const E_SLICE = 11;
const E_COMPOSITE = 12;
const E_FUNCLIT = 13;
const E_PAREN = 14;
const E_STAR = 15;
const E_TYPEASSERT = 16;
const E_KV = 17;
const E_IMAG = 18;

// types
const T_NAME = 30;
const T_PTR = 31;
const T_SLICE = 32;
const T_ARRAY = 33;
const T_MAP = 34;
const T_CHAN = 35;
const T_FUNC = 36;
const T_STRUCT = 37;
const T_INTERFACE = 38;
const T_ELLIPSIS = 39;
const T_UNION = 40;

// parts
const P_PARAMS = 50;
const P_PARAM = 51;
const P_FIELD = 52;
const P_METHOD = 53;
const P_LIST = 54;
const P_CASE = 55;
const P_SPEC = 56;
const P_TYPEPARAMS = 57;

// statements
const S_BLOCK = 70;
const S_EXPR = 71;
const S_ASSIGN = 72;
const S_INCDEC = 73;
const S_VAR = 74;
const S_CONST = 75;
const S_TYPE = 76;
const S_RETURN = 77;
const S_IF = 78;
const S_FOR = 79;
const S_RANGE = 80;
const S_SWITCH = 81;
const S_TYPESWITCH = 82;
const S_SELECT = 83;
const S_GO = 84;
const S_DEFER = 85;
const S_BREAK = 86;
const S_CONTINUE = 87;
const S_GOTO = 88;
const S_FALLTHROUGH = 89;
const S_LABELED = 90;
const S_SEND = 91;
const S_EMPTY = 92;

// declarations
const D_FUNC = 100;
const D_IMPORT = 101;

struct Node {
    int kind = 0;
    str text = "";
    str aux = "";
    List<int> kids = List<int>();
    int line = 0;
    str doc = "";
}

struct Tree {
    List<Node> nodes = List<Node>();

    fn add(ref self, int kind, str text, int line) : int {
        ref self.nodes.push(Node { kind: kind, text: text, line: line });
        self.nodes.len() - 1
    }

    fn kid(view self, int n, int i) : int {
        if n < 0 { return -1; }
        let ks = self.nodes[n].kids;
        if i < 0 || i >= ks.len() { return -1; }
        ks[i]
    }

    fn kindOf(view self, int n) : int { n < 0 ? 0 : self.nodes[n].kind }

    fn textOf(view self, int n) : str { n < 0 ? "" : self.nodes[n].text }
}

// File is one parsed .go file.
struct File {
    str path = "";
    str pkg = "";
    List<int> imports = List<int>();
    List<int> decls = List<int>();
    List<str> errors = List<str>();
}
