// std.crypto hashes bytes, not text (str has .bytes()), and the hash
// states and a Uuid's bytes are private.
// error: 10:27: error: type mismatch: expected List<u8>, got str
// error: 12:14: error: field total of Hasher is private
// error: 14:15: error: field b of Uuid is private
import std.crypto;
import std.uuid;

fn main() {
    let d = crypto.sha256("abc");
    var h = crypto.Hasher.new(crypto.Hash.Sha256);
    let n = h.total;
    let id = uuid.v4();
    let b = id.b;
}
