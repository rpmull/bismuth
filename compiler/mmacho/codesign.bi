// codesign: ad-hoc code signatures (a port of compiler/macho/codesign.go):
// an embedded-signature SuperBlob holding one CodeDirectory with a SHA-256
// hash of each 4 KB page of the file before the signature, as ld64 writes
// for `-adhoc_codesign`.

import std.crypto;

const CS_MAGIC_EMBEDDED = 4208856256;
const CS_MAGIC_CODEDIR = 4208856066;
const CS_SLOT_CODEDIR = 0;
const CS_HASH_SHA256 = 2;
const CS_ADHOC = 2;
const CS_LINKER_SIGNED = 131072;
const CS_EXECSEG_MAIN_BIN = 1;
const CS_PAGE_BITS = 12;
const CS_PAGE_SIZE = 4096;
const SUPER_BLOB_SIZE = 12;
const BLOB_INDEX_SIZE = 8;
const CODE_DIRECTORY_SIZE = 88;
const CS_VERSION = 132096;
const SHA256_SIZE = 32;

// signatureSize is the size of the signature for a file of codeLimit bytes.
fn signatureSize(int codeLimit, view str id) : int {
    let nhash = (codeLimit + CS_PAGE_SIZE - 1) / CS_PAGE_SIZE;
    SUPER_BLOB_SIZE + BLOB_INDEX_SIZE + CODE_DIRECTORY_SIZE + id.len() + 1 + nhash * SHA256_SIZE
}

fn be32(ref List<u8> b, int o, int v) {
    b[o] = u8((v >> 24) & 255);
    b[o + 1] = u8((v >> 16) & 255);
    b[o + 2] = u8((v >> 8) & 255);
    b[o + 3] = u8(v & 255);
}

fn be64(ref List<u8> b, int o, int v) {
    be32(ref b, o, v >> 32);
    be32(ref b, o + 4, v);
}

fn zeros(int n) : List<u8> {
    var b = List<u8>.withCapacity(n);
    var i = 0;
    while i < n {
        ref b.push(u8(0));
        i += 1;
    }
    b
}

// sha256Range hashes data[lo:hi].
fn sha256Range(view List<u8> data, int lo, int hi) : List<u8> {
    var part = List<u8>.withCapacity(hi - lo);
    var i = lo;
    while i < hi {
        ref part.push(data[i]);
        i += 1;
    }
    crypto.sha256(part)
}

fn copyIn(ref List<u8> dst, int at, view List<u8> src) {
    var i = 0;
    while i < src.len() {
        dst[at + i] = src[i];
        i += 1;
    }
}

fn copyStr(ref List<u8> dst, int at, view str s) {
    var i = 0;
    while i < s.len() {
        dst[at + i] = s.byteAt(i);
        i += 1;
    }
}

// sign returns the signature of data (the whole file before it); textSize
// is the size of the __TEXT segment, which starts at offset 0.
fn sign(view List<u8> data, view str id, int textSize) : List<u8> {
    let codeLimit = data.len();
    let nhash = (codeLimit + CS_PAGE_SIZE - 1) / CS_PAGE_SIZE;
    let size = signatureSize(codeLimit, id);
    var out = zeros(size);
    be32(ref out, 0, CS_MAGIC_EMBEDDED);
    be32(ref out, 4, size);
    be32(ref out, 8, 1);
    be32(ref out, 12, CS_SLOT_CODEDIR);
    be32(ref out, 16, SUPER_BLOB_SIZE + BLOB_INDEX_SIZE);
    let cd = SUPER_BLOB_SIZE + BLOB_INDEX_SIZE;
    let identOff = CODE_DIRECTORY_SIZE;
    let hashOff = identOff + id.len() + 1;
    be32(ref out, cd, CS_MAGIC_CODEDIR);
    be32(ref out, cd + 4, size - cd);
    be32(ref out, cd + 8, CS_VERSION);
    be32(ref out, cd + 12, CS_ADHOC | CS_LINKER_SIGNED);
    be32(ref out, cd + 16, hashOff);
    be32(ref out, cd + 20, identOff);
    be32(ref out, cd + 24, 0);
    be32(ref out, cd + 28, nhash);
    be32(ref out, cd + 32, codeLimit);
    out[cd + 36] = u8(SHA256_SIZE);
    out[cd + 37] = u8(CS_HASH_SHA256);
    out[cd + 38] = u8(0);
    out[cd + 39] = u8(CS_PAGE_BITS);
    be64(ref out, cd + 64, 0);
    be64(ref out, cd + 72, textSize);
    be64(ref out, cd + 80, CS_EXECSEG_MAIN_BIN);
    copyStr(ref out, cd + identOff, id);
    var i = 0;
    while i < nhash {
        var end = (i + 1) * CS_PAGE_SIZE;
        if end > codeLimit { end = codeLimit; }
        copyIn(ref out, cd + hashOff + i * SHA256_SIZE, sha256Range(data, i * CS_PAGE_SIZE, end));
        i += 1;
    }
    out
}
