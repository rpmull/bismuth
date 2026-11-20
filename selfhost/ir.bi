// ir: the intermediate representation. A function is a list of basic
// blocks over virtual registers (vregs). Instructions are stored as
// parallel lists; each block lists the ids of its instructions in order.

const O_NOP = 0;
const O_CONST = 1;
const O_MOV = 2;
const O_ADD = 3;
const O_SUB = 4;
const O_MUL = 5;
const O_DIV = 6;
const O_REM = 7;
const O_AND = 8;
const O_OR = 9;
const O_XOR = 10;
const O_SHL = 11;
const O_SHR = 12;
const O_NEG = 13;
const O_NOT = 14;
const O_CMP = 15;
const O_LOAD = 16;
const O_STORE = 17;
const O_GADDR = 18;
const O_CALL = 19;
const O_SYSCALL = 20;
const O_JMP = 21;
const O_BR = 22;
const O_BRCMP = 23;
const O_RET = 24;
const O_SLOT = 25;
const O_MULHI = 26;

// condition codes
const CC_EQ = 0;
const CC_NE = 1;
const CC_LT = 2;
const CC_LE = 3;
const CC_GT = 4;
const CC_GE = 5;
const CC_ULT = 6;
const CC_ULE = 7;
const CC_UGT = 8;
const CC_UGE = 9;

fn negateCC(int cc) : int {
    match cc {
        0 => CC_NE,
        1 => CC_EQ,
        2 => CC_GE,
        3 => CC_GT,
        4 => CC_LE,
        5 => CC_LT,
        6 => CC_UGE,
        7 => CC_UGT,
        8 => CC_ULE,
        _ => CC_ULT,
    }
}

// swapCC gives the condition with its operands exchanged.
fn swapCC(int cc) : int {
    match cc {
        2 => CC_GT,
        3 => CC_GE,
        4 => CC_LT,
        5 => CC_LE,
        6 => CC_UGT,
        7 => CC_UGE,
        8 => CC_ULT,
        9 => CC_ULE,
        _ => cc,
    }
}

fn evalCC(int cc, int x, int y) : bool {
    match cc {
        0 => x == y,
        1 => x != y,
        2 => x < y,
        3 => x <= y,
        4 => x > y,
        5 => x >= y,
        6 => ult(x, y),
        7 => x == y || ult(x, y),
        8 => ult(y, x),
        _ => x == y || ult(y, x),
    }
}

fn ult(int x, int y) : bool {
    if x >= 0 && y >= 0 { return x < y; }
    if x < 0 && y < 0 { return x < y; }
    x >= 0
}

// Memory tags (the d field of LOAD and STORE): 0 unknown, 1 a List or
// StrBuf header, 2 a string (never written once made), TAG_FIELD + t a
// field of struct type t, TAG_ELEM + e an element of a List<e>.
const TAG_FIELD = 1000;
const TAG_ELEM = 1000000;

// mayAlias reports whether two accesses can touch the same memory; the
// offsets matter for headers and fields, which are reached from the
// object's own pointer.
fn mayAlias(int t1, int off1, int t2, int off2) : bool {
    if t1 == 0 || t2 == 0 { return true; }
    if t1 != t2 { return false; }
    if t1 >= TAG_ELEM { return true; }
    off1 == off2
}

// Inst fields: op, dst, a, b, c, d, imm.
//   CONST  dst = imm
//   MOV    dst = a
//   binop  dst = a op b
//   NEG/NOT dst = op a
//   CMP    dst = (a cc b), cc in c
//   LOAD   dst = mem[a + imm], size c (1 or 8), memory tag d
//   STORE  mem[a + imm] = b, size c, memory tag d
//   GADDR  dst = address of data offset imm
//   SLOT   dst = address of stack slot imm
//   CALL   dst = function imm (args a..a+b in the arg pool); dst -1 when unused
//   SYSCALL dst = syscall (args a..a+b)
//   JMP    goto block a
//   BR     if a != 0 goto block b else block c
//   BRCMP  if (a cc b) goto block imm else block d, cc in c
//   RET    return a (-1: no value)
//   MULHI  dst = high 64 bits of the signed 128-bit product a * b
struct Func {
    str name;
    bool noReturn;
    bool noInline;
    int nparams;
    int nvregs;
    int nslots;
    List<int> op;
    List<int> dst;
    List<int> a;
    List<int> b;
    List<int> c;
    List<int> d;
    List<int> imm;
    List<int> args;
    List<List<int>> blocks;
}

fn newFunc(str name, int nparams) : Func {
    Func {
        name: name, noReturn: false, noInline: false, nparams: nparams, nvregs: nparams, nslots: 0,
        op: List<int>(), dst: List<int>(), a: List<int>(), b: List<int>(), c: List<int>(), d: List<int>(), imm: List<int>(),
        args: List<int>(), blocks: List<List<int>>(),
    }
}

impl Func {
    fn newReg(ref self) : int {
        self.nvregs += 1;
        self.nvregs - 1
    }

    fn newBlock(ref self) : int {
        ref self.blocks.push(List<int>());
        self.blocks.len() - 1
    }

    fn inst(ref self, int op, int dst, int a, int b, int c, int d, int imm) : int {
        let id = self.op.len();
        ref self.op.push(op);
        ref self.dst.push(dst);
        ref self.a.push(a);
        ref self.b.push(b);
        ref self.c.push(c);
        ref self.d.push(d);
        ref self.imm.push(imm);
        id
    }

    fn isTerm(view self, int i) : bool {
        let o = self.op[i];
        o == O_JMP || o == O_BR || o == O_BRCMP || o == O_RET
    }

    // terminated reports whether block b already ends in a jump or return.
    fn terminated(view self, int b) : bool {
        let n = self.blocks[b].len();
        n > 0 && self.isTerm(self.blocks[b][n - 1])
    }

    fn argCount(view self, int i) : int { self.b[i] }
    fn arg(view self, int i, int k) : int { self.args[self.a[i] + k] }

    // succs lists the blocks a terminator can jump to.
    fn succs(view self, int blk) : List<int> {
        var out = List<int>();
        let n = self.blocks[blk].len();
        if n == 0 { return out; }
        let t = self.blocks[blk][n - 1];
        let o = self.op[t];
        if o == O_JMP { ref out.push(self.a[t]); }
        else if o == O_BR {
            ref out.push(self.b[t]);
            ref out.push(self.c[t]);
        } else if o == O_BRCMP {
            ref out.push(self.imm[t]);
            ref out.push(self.d[t]);
        }
        out
    }

    fn succCount(view self, int blk) : int {
        let n = self.blocks[blk].len();
        if n == 0 { return 0; }
        let o = self.op[self.blocks[blk][n - 1]];
        if o == O_JMP { return 1; }
        if o == O_BR || o == O_BRCMP { return 2; }
        0
    }

    fn succAt(view self, int blk, int k) : int {
        let t = self.blocks[blk][self.blocks[blk].len() - 1];
        let o = self.op[t];
        if o == O_JMP { return self.a[t]; }
        if o == O_BR { return if k == 0 { self.b[t] } else { self.c[t] }; }
        if k == 0 { self.imm[t] } else { self.d[t] }
    }

    // useCount is the number of registers instruction i reads; useAt gives them.
    fn useCount(view self, int i) : int {
        let o = self.op[i];
        if o == O_CONST || o == O_GADDR || o == O_SLOT || o == O_JMP || o == O_NOP { return 0; }
        if o == O_CALL || o == O_SYSCALL { return self.b[i]; }
        if o == O_MOV || o == O_NEG || o == O_NOT || o == O_LOAD || o == O_BR { return 1; }
        if o == O_RET { return if self.a[i] >= 0 { 1 } else { 0 }; }
        2
    }

    fn useAt(view self, int i, int k) : int {
        let o = self.op[i];
        if o == O_CALL || o == O_SYSCALL { return self.args[self.a[i] + k]; }
        if k == 0 { self.a[i] } else { self.b[i] }
    }

    // hasDst reports whether instruction i writes its dst register.
    fn hasDst(view self, int i) : bool {
        let o = self.op[i];
        if o == O_STORE || o == O_JMP || o == O_BR || o == O_BRCMP || o == O_RET || o == O_NOP { return false; }
        self.dst[i] >= 0
    }

    // uses lists the registers instruction i reads.
    fn uses(view self, int i) : List<int> {
        var out = List<int>();
        let o = self.op[i];
        if o == O_CONST || o == O_GADDR || o == O_SLOT || o == O_JMP || o == O_NOP { return out; }
        if o == O_CALL || o == O_SYSCALL {
            var k = 0;
            while k < self.b[i] {
                ref out.push(self.args[self.a[i] + k]);
                k += 1;
            }
            return out;
        }
        if o == O_MOV || o == O_NEG || o == O_NOT || o == O_LOAD || o == O_BR {
            ref out.push(self.a[i]);
            return out;
        }
        if o == O_RET {
            if self.a[i] >= 0 { ref out.push(self.a[i]); }
            return out;
        }
        ref out.push(self.a[i]);
        ref out.push(self.b[i]);
        out
    }

    // isPure reports whether instruction i can be removed when its result is unused.
    fn isPure(view self, int i) : bool {
        let o = self.op[i];
        o == O_CONST || o == O_MOV || (o >= O_ADD && o <= O_LOAD && o != O_DIV && o != O_REM) || o == O_GADDR || o == O_SLOT || o == O_MULHI
    }
}

// Program is the whole compiled program: its functions and its data.
struct Program {
    List<Func> funcs;
    List<u8> data;
    int entry;
    int initFn;
    int exitFn;
}
