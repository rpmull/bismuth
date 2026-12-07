// mcpp.ast: arena-indexed C++ AST nodes (types, declarations, statements, expressions).

// Declaration kinds
const DK_NAMESPACE = 1;
const DK_STRUCT = 2;
const DK_CLASS = 3;
const DK_ENUM = 4;
const DK_FUNC = 5;
const DK_VAR = 6;
const DK_TYPEDEF = 7;
const DK_USING = 8;
const DK_USING_NS = 9;
const DK_MACRO_CONST = 10;
const DK_RAW = 11;

// Statement kinds
const SK_BLOCK = 1;
const SK_VAR = 2;
const SK_EXPR = 3;
const SK_RETURN = 4;
const SK_IF = 5;
const SK_WHILE = 6;
const SK_DOWHILE = 7;
const SK_FOR = 8;
const SK_RANGE_FOR = 9;
const SK_SWITCH = 10;
const SK_BREAK = 11;
const SK_CONTINUE = 12;
const SK_TRY = 13;
const SK_THROW = 14;
const SK_EMPTY = 15;
const SK_RAW = 16;

// Expression kinds
const EK_INT = 1;
const EK_FLOAT = 2;
const EK_BOOL = 3;
const EK_CHAR = 4;
const EK_STR = 5;
const EK_RAW_STR = 6;
const EK_NULL = 7;
const EK_IDENT = 8;
const EK_THIS = 9;
const EK_UNARY = 10;
const EK_BINARY = 11;
const EK_TERNARY = 12;
const EK_CALL = 13;
const EK_MEMBER = 14;
const EK_INDEX = 15;
const EK_CAST = 16;
const EK_INIT_LIST = 17;
const EK_LAMBDA = 18;
const EK_NEW = 19;
const EK_DELETE = 20;
const EK_SIZEOF = 21;
const EK_PAREN = 22;
const EK_RAW = 23;

struct CppType {
    str name = "";
    List<int> templateArgs = List<int>();
    List<str> templateExprArgs = List<str>(); // e.g. `16` in `std::array<int, 16>`
    bool isConst = false;
    bool isRef = false;
    bool isRValueRef = false;
    int ptrDepth = 0;
    str arraySize = "";
    bool isFuncPtr = false;
    List<int> fnParams = List<int>();
    int fnRet = -1;
}

struct CppParam {
    str name = "";
    int typeId = -1;
    int defaultExpr = -1;
    bool isVariadic = false;
}

struct CppInitItem {
    str fieldName = "";
    List<int> args = List<int>();
}

struct CppDecl {
    int kind = 0;
    str name = "";
    str ownerClass = "";
    str doc = "";
    int line = 0;
    bool isPriv = false;
    bool isStatic = false;
    bool isConst = false;
    bool isConstexpr = false;
    bool isVirtual = false;
    bool isPureVirtual = false;
    bool isOverride = false;
    bool isInline = false;
    bool isCtor = false;
    bool isDtor = false;
    bool isDefaulted = false;
    bool isDeleted = false;
    bool isFriend = false;
    bool isOperator = false;
    str opSym = "";
    bool isScopedEnum = false;
    bool isAnonNs = false;
    List<str> templateParams = List<str>();
    List<str> baseClasses = List<str>();
    int typeId = -1;
    int retTypeId = -1;
    int initExpr = -1;
    int bodyStmt = -1;
    List<CppParam> params = List<CppParam>();
    List<CppInitItem> inits = List<CppInitItem>();
    List<int> children = List<int>();
    List<str> enumNames = List<str>();
    List<int> enumVals = List<int>();
    str rawText = "";
}

struct CppSwitchCase {
    List<int> values = List<int>();
    bool isDefault = false;
    List<int> stmts = List<int>();
    bool fallsThrough = false;
}

struct CppStmt {
    int kind = 0;
    int line = 0;
    List<int> stmts = List<int>();
    str varName = "";
    List<str> varNames = List<str>();
    int varType = -1;
    bool isConst = false;
    bool isStatic = false;
    bool isRef = false;
    bool isFlat = false;
    int expr = -1;
    int cond = -1;
    int step = -1;
    int initStmt = -1;
    int thenStmt = -1;
    int elseStmt = -1;
    int bodyStmt = -1;
    List<CppSwitchCase> cases = List<CppSwitchCase>();
    int catchBody = -1;
    str catchParam = "";
    str rawText = "";
}

struct CppExpr {
    int kind = 0;
    int line = 0;
    str text = "";
    str op = "";
    bool isPostfix = false;
    bool isArrow = false;
    int lhs = -1;
    int rhs = -1;
    int cond = -1;
    int typeId = -1;
    List<int> args = List<int>();
    List<int> templateArgs = List<int>();
    List<str> fieldNames = List<str>();
    List<CppParam> lambdaParams = List<CppParam>();
    int lambdaRet = -1;
    int lambdaBody = -1;
}

struct CppAst {
    List<CppType> types = List<CppType>();
    List<CppDecl> decls = List<CppDecl>();
    List<CppStmt> stmts = List<CppStmt>();
    List<CppExpr> exprs = List<CppExpr>();
}

impl CppAst {
    fn new() : CppAst { CppAst {} }

    fn addType(ref self, CppType t) : int {
        let id = self.types.len();
        ref self.types.push(t);
        id
    }

    fn addDecl(ref self, CppDecl d) : int {
        let id = self.decls.len();
        ref self.decls.push(d);
        id
    }

    fn addStmt(ref self, CppStmt s) : int {
        let id = self.stmts.len();
        ref self.stmts.push(s);
        id
    }

    fn addExpr(ref self, CppExpr e) : int {
        let id = self.exprs.len();
        ref self.exprs.push(e);
        id
    }
}
