import std.io.compression.deflate;
import std.io.compression.gzip;

// Deflate: 8 MB of mixed data (text-like runs, repeats and noise),
// compressed at levels 1, 6 and 9 and decompressed again.
fn main() {
    let n = 8 << 20;
    var data = List<u8>.withCapacity(n);
    var seed = 987654321;
    var i = 0;
    while i < n {
        seed = (seed * 6364136223846793005 + 1442695040888963407) & 0x7fffffffffffffff;
        let kind = (seed >> 33) % 8;
        let run = int((seed >> 40) % 60) + 4;
        for k in 0..run {
            if i >= n { break; }
            if kind < 4 {
                ref data.push(u8.wrap(97 + ((i * 7 + k * k) % 26)));
            } else if kind < 6 && i > 4096 {
                ref data.push(data[i - 1 - int((seed >> 20) % 4000)]);
            } else {
                seed = (seed * 6364136223846793005 + 1442695040888963407) & 0x7fffffffffffffff;
                ref data.push(u8.wrap(seed >> 35));
            }
            i += 1;
        }
    }
    var sizes = 0;
    var check = 0;
    for level in [1, 6, 9] {
        let packed = deflate.compress(data, level);
        sizes += packed.len();
        let back = deflate.decompress(packed).expect("round trip");
        assert(back.len() == data.len(), "size after the round trip");
        check = check ^ int(deflate.crc32(back));
    }
    let gz = gzip.compress(data);
    let back = gzip.decompress(gz).expect("gzip round trip");
    print("{data.len()} {sizes} {gz.len()} {check} {back.len()}");
}
