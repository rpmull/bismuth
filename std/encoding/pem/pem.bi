// pem: the textual armor of keys and certificates (RFC 7468): base64
// between "-----BEGIN label-----" and "-----END label-----" lines.
//
//   let text = pem.encode("PUBLIC KEY", spkiBytes);
//   let block = pem.decode(text)?;                 // block.label, block.bytes
//   for b in pem.decodeAll(chain)? { ... }          // a certificate chain
//
// Headers inside a block (RFC 1421's "Proc-Type: ..." of encrypted
// OpenSSL keys) are not supported: such a block fails to decode.

import std.encoding.base64;

// Block is one decoded PEM block.
struct Block {
    str label;
    List<u8> bytes;
}

// encode armors bytes under label, in lines of 64 characters.
fn encode(view str label, view List<u8> bytes) : str {
    let b64 = base64.encode(bytes);
    var out = StrBuf.withCapacity(b64.len() + b64.len() / 64 + 2 * label.len() + 40);
    ref out.write("-----BEGIN {label}-----\n");
    var i = 0;
    while i < b64.len() {
        let j = min(i + 64, b64.len());
        ref out.write(b64.sub(i, j));
        ref out.write("\n");
        i = j;
    }
    ref out.write("-----END {label}-----\n");
    ref out.take()
}

// decode reads the first block in text; text before it (comments, other
// lines) is skipped.
fn decode(view str text) : Block ! ParseError {
    var at = 0;
    let b = next(text, ref at)?;
    if b == null { return ParseError.Invalid("no PEM block"); }
    b
}

// decodeAll reads every block in text, in order.
fn decodeAll(view str text) : List<Block> ! ParseError {
    var out = List<Block>();
    var at = 0;
    loop {
        let b = next(text, ref at)?;
        if b == null { break; }
        ref out.push(b);
    }
    out
}

// next reads the block starting at or after at and moves at past it;
// null when there is none.
fn next(view str text, ref int at) : Block? ! ParseError {
    let rest = text.sub(at, text.len());
    let begin = rest.find("-----BEGIN ");
    if begin == null { return null; }
    let labelStart = begin + 11;
    let close = rest.sub(labelStart, rest.len()).find("-----");
    if close == null { return ParseError.Invalid("unterminated BEGIN line"); }
    let label = rest.sub(labelStart, labelStart + close);
    if label.contains("\n") { return ParseError.Invalid("unterminated BEGIN line"); }
    let bodyStart = labelStart + close + 5;
    let endLine = "-----END {label}-----";
    let end = rest.sub(bodyStart, rest.len()).find(endLine);
    if end == null { return ParseError.Invalid("no END line for {label}"); }
    let body = rest.sub(bodyStart, bodyStart + end);
    if body.contains(":") { return ParseError.Invalid("PEM headers are not supported"); }
    let bytes = base64.decode(body)?;
    at = at + bodyStart + end + endLine.len();
    Block { label: label, bytes: bytes }
}
