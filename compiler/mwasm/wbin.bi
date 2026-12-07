// mwasm.wbin: WebAssembly binary encoding: a byte buffer with LEB128
// integers, IEEE floats, names and the opcodes the backend emits.

// value types
const T_I32 = 0x7F;
const T_I64 = 0x7E;
const T_F32 = 0x7D;
const T_F64 = 0x7C;
const T_V128 = 0x7B;
const T_FUNCREF = 0x70;
const T_EMPTY = 0x40;

// sections
const SEC_CUSTOM = 0;
const SEC_TYPE = 1;
const SEC_IMPORT = 2;
const SEC_FUNCTION = 3;
const SEC_TABLE = 4;
const SEC_MEMORY = 5;
const SEC_GLOBAL = 6;
const SEC_EXPORT = 7;
const SEC_START = 8;
const SEC_ELEMENT = 9;
const SEC_CODE = 10;
const SEC_DATA = 11;
const SEC_DATACOUNT = 12;

// control
const OP_UNREACHABLE = 0x00;
const OP_NOP = 0x01;
const OP_BLOCK = 0x02;
const OP_LOOP = 0x03;
const OP_IF = 0x04;
const OP_ELSE = 0x05;
const OP_END = 0x0B;
const OP_BR = 0x0C;
const OP_BR_IF = 0x0D;
const OP_BR_TABLE = 0x0E;
const OP_RETURN = 0x0F;
const OP_CALL = 0x10;
const OP_CALL_INDIRECT = 0x11;
const OP_DROP = 0x1A;
const OP_SELECT = 0x1B;
const OP_LOCAL_GET = 0x20;
const OP_LOCAL_SET = 0x21;
const OP_LOCAL_TEE = 0x22;
const OP_GLOBAL_GET = 0x23;
const OP_GLOBAL_SET = 0x24;

// memory
const OP_I32_LOAD = 0x28;
const OP_I64_LOAD = 0x29;
const OP_F32_LOAD = 0x2A;
const OP_F64_LOAD = 0x2B;
const OP_I32_LOAD8_S = 0x2C;
const OP_I32_LOAD8_U = 0x2D;
const OP_I32_LOAD16_S = 0x2E;
const OP_I32_LOAD16_U = 0x2F;
const OP_I64_LOAD8_U = 0x31;
const OP_I64_LOAD16_U = 0x33;
const OP_I64_LOAD32_U = 0x35;
const OP_I32_STORE = 0x36;
const OP_I64_STORE = 0x37;
const OP_F32_STORE = 0x38;
const OP_F64_STORE = 0x39;
const OP_I32_STORE8 = 0x3A;
const OP_I32_STORE16 = 0x3B;
const OP_I64_STORE8 = 0x3C;
const OP_I64_STORE16 = 0x3D;
const OP_I64_STORE32 = 0x3E;
const OP_MEMORY_SIZE = 0x3F;
const OP_MEMORY_GROW = 0x40;

// constants
const OP_I32_CONST = 0x41;
const OP_I64_CONST = 0x42;
const OP_F32_CONST = 0x43;
const OP_F64_CONST = 0x44;

// i32 compares
const OP_I32_EQZ = 0x45;
const OP_I32_EQ = 0x46;
const OP_I32_NE = 0x47;
const OP_I32_LT_S = 0x48;
const OP_I32_LT_U = 0x49;
const OP_I32_GT_S = 0x4A;
const OP_I32_GT_U = 0x4B;
const OP_I32_LE_S = 0x4C;
const OP_I32_LE_U = 0x4D;
const OP_I32_GE_S = 0x4E;
const OP_I32_GE_U = 0x4F;
// i64 compares
const OP_I64_EQZ = 0x50;
const OP_I64_EQ = 0x51;
const OP_I64_NE = 0x52;
const OP_I64_LT_S = 0x53;
const OP_I64_LT_U = 0x54;
const OP_I64_GT_S = 0x55;
const OP_I64_GT_U = 0x56;
const OP_I64_LE_S = 0x57;
const OP_I64_LE_U = 0x58;
const OP_I64_GE_S = 0x59;
const OP_I64_GE_U = 0x5A;
// f32 / f64 compares
const OP_F32_EQ = 0x5B;
const OP_F32_NE = 0x5C;
const OP_F32_LT = 0x5D;
const OP_F32_GT = 0x5E;
const OP_F32_LE = 0x5F;
const OP_F32_GE = 0x60;
const OP_F64_EQ = 0x61;
const OP_F64_NE = 0x62;
const OP_F64_LT = 0x63;
const OP_F64_GT = 0x64;
const OP_F64_LE = 0x65;
const OP_F64_GE = 0x66;

// i32 arithmetic
const OP_I32_CLZ = 0x67;
const OP_I32_CTZ = 0x68;
const OP_I32_POPCNT = 0x69;
const OP_I32_ADD = 0x6A;
const OP_I32_SUB = 0x6B;
const OP_I32_MUL = 0x6C;
const OP_I32_DIV_S = 0x6D;
const OP_I32_DIV_U = 0x6E;
const OP_I32_REM_S = 0x6F;
const OP_I32_REM_U = 0x70;
const OP_I32_AND = 0x71;
const OP_I32_OR = 0x72;
const OP_I32_XOR = 0x73;
const OP_I32_SHL = 0x74;
const OP_I32_SHR_S = 0x75;
const OP_I32_SHR_U = 0x76;
const OP_I32_ROTL = 0x77;
const OP_I32_ROTR = 0x78;
// i64 arithmetic
const OP_I64_CLZ = 0x79;
const OP_I64_CTZ = 0x7A;
const OP_I64_POPCNT = 0x7B;
const OP_I64_ADD = 0x7C;
const OP_I64_SUB = 0x7D;
const OP_I64_MUL = 0x7E;
const OP_I64_DIV_S = 0x7F;
const OP_I64_DIV_U = 0x80;
const OP_I64_REM_S = 0x81;
const OP_I64_REM_U = 0x82;
const OP_I64_AND = 0x83;
const OP_I64_OR = 0x84;
const OP_I64_XOR = 0x85;
const OP_I64_SHL = 0x86;
const OP_I64_SHR_S = 0x87;
const OP_I64_SHR_U = 0x88;
const OP_I64_ROTL = 0x89;
const OP_I64_ROTR = 0x8A;
// f32 arithmetic
const OP_F32_ABS = 0x8B;
const OP_F32_NEG = 0x8C;
const OP_F32_CEIL = 0x8D;
const OP_F32_FLOOR = 0x8E;
const OP_F32_TRUNC = 0x8F;
const OP_F32_NEAREST = 0x90;
const OP_F32_SQRT = 0x91;
const OP_F32_ADD = 0x92;
const OP_F32_SUB = 0x93;
const OP_F32_MUL = 0x94;
const OP_F32_DIV = 0x95;
const OP_F32_MIN = 0x96;
const OP_F32_MAX = 0x97;
const OP_F32_COPYSIGN = 0x98;
// f64 arithmetic
const OP_F64_ABS = 0x99;
const OP_F64_NEG = 0x9A;
const OP_F64_CEIL = 0x9B;
const OP_F64_FLOOR = 0x9C;
const OP_F64_TRUNC = 0x9D;
const OP_F64_NEAREST = 0x9E;
const OP_F64_SQRT = 0x9F;
const OP_F64_ADD = 0xA0;
const OP_F64_SUB = 0xA1;
const OP_F64_MUL = 0xA2;
const OP_F64_DIV = 0xA3;
const OP_F64_MIN = 0xA4;
const OP_F64_MAX = 0xA5;
const OP_F64_COPYSIGN = 0xA6;

// conversions
const OP_I32_WRAP_I64 = 0xA7;
const OP_I64_EXTEND_I32_S = 0xAC;
const OP_I64_EXTEND_I32_U = 0xAD;
const OP_F32_CONVERT_I32_S = 0xB2;
const OP_F32_CONVERT_I32_U = 0xB3;
const OP_F32_CONVERT_I64_S = 0xB4;
const OP_F32_CONVERT_I64_U = 0xB5;
const OP_F32_DEMOTE_F64 = 0xB6;
const OP_F64_CONVERT_I32_S = 0xB7;
const OP_F64_CONVERT_I32_U = 0xB8;
const OP_F64_CONVERT_I64_S = 0xB9;
const OP_F64_CONVERT_I64_U = 0xBA;
const OP_F64_PROMOTE_F32 = 0xBB;
const OP_I32_REINTERPRET_F32 = 0xBC;
const OP_I64_REINTERPRET_F64 = 0xBD;
const OP_F32_REINTERPRET_I32 = 0xBE;
const OP_F64_REINTERPRET_I64 = 0xBF;
const OP_I32_EXTEND8_S = 0xC0;
const OP_I32_EXTEND16_S = 0xC1;
const OP_I64_EXTEND8_S = 0xC2;
const OP_I64_EXTEND16_S = 0xC3;
const OP_I64_EXTEND32_S = 0xC4;

// 0xFC prefix: saturating truncation and bulk memory
const OP_PREFIX_FC = 0xFC;
const FC_I32_TRUNC_SAT_F32_S = 0;
const FC_I32_TRUNC_SAT_F32_U = 1;
const FC_I32_TRUNC_SAT_F64_S = 2;
const FC_I32_TRUNC_SAT_F64_U = 3;
const FC_I64_TRUNC_SAT_F32_S = 4;
const FC_I64_TRUNC_SAT_F32_U = 5;
const FC_I64_TRUNC_SAT_F64_S = 6;
const FC_I64_TRUNC_SAT_F64_U = 7;
const FC_MEMORY_COPY = 10;
const FC_MEMORY_FILL = 11;

// Buf is a growing byte buffer with the encoders the module writer uses.
struct Buf {
    List<u8> b;

    fn new() : Buf { Buf { b: List<u8>() } }

    fn len(view self) : int { self.b.len() }

    fn byte(ref self, int x) { ref self.b.push(u8.wrap(x)); }

    // u32 writes an unsigned LEB128 integer.
    fn u32(ref self, int x0) {
        var x = x0;
        loop {
            let low = x & 127;
            x = (x >> 7) & 0x1FFFFFFFFFFFFFF;
            if x == 0 {
                ref self.b.push(u8.wrap(low));
                break;
            }
            ref self.b.push(u8.wrap(low | 128));
        }
    }

    // s64 writes a signed LEB128 integer (i32.const and i64.const both
    // take one; an i32 constant must be in i32's range).
    fn s64(ref self, int x0) {
        var x = x0;
        loop {
            let low = x & 127;
            x = x >> 7;
            let done = (x == 0 && (low & 64) == 0) || (x == -1 && (low & 64) != 0);
            if done {
                ref self.b.push(u8.wrap(low));
                break;
            }
            ref self.b.push(u8.wrap(low | 128));
        }
    }

    // fixed32 writes x as a padded 5-byte LEB128 (sizes patched later).
    fn fixed32(ref self, int x) {
        var i = 0;
        while i < 5 {
            var c = (x >> (7 * i)) & 127;
            if i < 4 { c = c | 128; }
            ref self.b.push(u8.wrap(c));
            i += 1;
        }
    }

    fn patch32(ref self, int at, int x) {
        var i = 0;
        while i < 5 {
            var c = (x >> (7 * i)) & 127;
            if i < 4 { c = c | 128; }
            self.b[at + i] = u8.wrap(c);
            i += 1;
        }
    }

    fn le32(ref self, int x) {
        var i = 0;
        while i < 4 {
            ref self.b.push(u8.wrap(x >> (8 * i)));
            i += 1;
        }
    }

    fn le64(ref self, int x) {
        var i = 0;
        while i < 8 {
            ref self.b.push(u8.wrap(x >> (8 * i)));
            i += 1;
        }
    }

    fn f32bits(ref self, int bits) { ref self.le32(bits); }
    fn f64bits(ref self, int bits) { ref self.le64(bits); }

    fn name(ref self, view str s) {
        ref self.u32(s.len());
        var i = 0;
        while i < s.len() {
            ref self.b.push(s.byteAt(i));
            i += 1;
        }
    }

    fn bytes(ref self, view List<u8> xs) {
        for x in xs { ref self.b.push(x); }
    }

    fn append(ref self, view Buf o) {
        for x in o.b { ref self.b.push(x); }
    }

    // section writes a section id, the size of body and body.
    fn section(ref self, int id, view Buf body) {
        ref self.byte(id);
        ref self.u32(body.len());
        ref self.append(body);
    }

    // memarg writes a load or store's alignment (log2) and offset.
    fn memarg(ref self, int align, int offset) {
        ref self.u32(align);
        ref self.u32(offset);
    }

    fn fc(ref self, int sub) {
        ref self.byte(OP_PREFIX_FC);
        ref self.u32(sub);
    }
}
