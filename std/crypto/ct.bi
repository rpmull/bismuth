// Little-endian loads and stores and constant-time helpers shared by the
// ciphers, MACs and curves. Nothing here branches or indexes on its
// arguments' values.

// Every target is little-endian (x86-64, arm64) and allows unaligned
// loads, so these are single loads and stores.
fn le32(*u8 p, int i) : u32 unsafe { mem.cast<u32>(mem.offset(p, i))[0] }

fn le64(*u8 p, int i) : u64 unsafe { mem.cast<u64>(mem.offset(p, i))[0] }

fn putLe32(*u8 p, int i, u32 v) unsafe { mem.cast<u32>(mem.offset(p, i))[0] = v; }

fn putLe64(*u8 p, int i, u64 v) unsafe { mem.cast<u64>(mem.offset(p, i))[0] = v; }

// ctEqualRaw reports whether the n bytes at a and b are equal, in time
// that depends only on n.
fn ctEqualRaw(*u8 a, *u8 b, int n) : bool unsafe {
    var u32 acc = 0;
    var i = 0;
    while i < n {
        acc = acc | u32(a[i] ^ b[i]);
        i += 1;
    }
    ((acc - 1) >> 31) == 1
}

// ctMask64 is all ones when bit is 1 and zero when it is 0.
fn ctMask64(u64 bit) : u64 { 0 - bit }

// ctIsZero64 is 1 when x is zero and 0 otherwise.
fn ctIsZero64(u64 x) : u64 { 1 ^ ((x | (0 - x)) >> 63) }

// ctEq64 is 1 when a == b and 0 otherwise.
fn ctEq64(u64 a, u64 b) : u64 { ctIsZero64(a ^ b) }

// wipe zeroes the n bytes at p, for key material on the stack.
fn wipe(*u8 p, int n) unsafe { core.memset(p, 0, n); }

// bytesOf copies the n bytes at p into a new list.
fn bytesOf(*u8 p, int n) : List<u8> unsafe {
    let out = mem.alloc<u8>(max(n, 1));
    if n > 0 { core.memcpy(out, p, n); }
    List<u8>.fromRaw(out, n, max(n, 1))
}

// dataOf is the address of a list's bytes.
fn dataOf(view List<u8> b) : *u8 unsafe { b.asSlice().data() }
