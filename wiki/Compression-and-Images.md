# Compression and images

Bismuth's standard library reads and writes the common compressed formats
without a C library: deflate and its zlib and gzip framings in
`std.io.compression`, and PNG in `std.gfx.image`. All of it is Bismuth
code compiled with your program, and it gives the same bytes on every OS.

| Module | What |
|---|---|
| `std.io.compression.deflate` | deflate (RFC 1951), streams, CRC-32 and Adler-32 |
| `std.io.compression.zlib` | zlib streams (RFC 1950), as PNG uses them |
| `std.io.compression.gzip` | `.gz` files and HTTP's `Content-Encoding: gzip` (RFC 1952) |
| `std.gfx.image` | `Image` with PNG decoding and encoding |
| `std.io.compression.lz4` | LZ4 blocks, faster and larger; see [Networking](Networking.md#lz4) |

## A tour

This program gzips a log and reads it back, decodes the same data as a
stream arriving in pieces, then draws a checkerboard and saves it as a PNG:

```bismuth
import std.io.fs;
import std.io.compression.deflate;
import std.io.compression.gzip;
import std.gfx.image;

fn main() : void ! image.PngError {
    // one shot: a whole buffer in, a whole buffer out
    var log = StrBuf.new();
    for i in 0..500 { ref log.write("frame {i}: 16.6 ms, 1200 draws\n"); }
    let text = (ref log.take()).bytes();
    let packed = gzip.compress(text);
    print("log: {text.len} bytes, gzipped {packed.len}");
    let back = gzip.decompress(packed).expect("our own gzip");
    print("same after the round trip: {deflate.crc32(back) == deflate.crc32(text)}");

    // a stream: feed pieces as they arrive, take output as it is ready
    var inf = deflate.Inflater.new(deflate.Format.Gzip);
    var got = 0;
    var i = 0;
    while i < packed.len {
        let end = min(i + 100, packed.len);
        let piece = packed.asSlice().sub(i, end).toList();
        got += (ref inf.write(piece)).expect("valid gzip").len;
        i = end;
    }
    print("streamed: {got} bytes, complete {(ref inf.finish()).isOk()}");

    // a PNG: draw, save, load
    var img = image.Image.new(64, 64);
    for y in 0..64 {
        for x in 0..64 {
            let dark = (x / 8 + y / 8) % 2 == 0;
            img[x, y] = dark ? image.Color.new(40, 40, 60) : image.Color.new(230, 200, 90);
        }
    }
    img.savePng("checker.png")?;
    let loaded = image.Image.loadPng("checker.png")?;
    let file = fs.read("checker.png")?;
    print("checker.png: {file.len} bytes, {loaded.w}x{loaded.h}, corner {loaded[0, 0]}");
    fs.remove("checker.png")?;
}
```

```
log: 15390 bytes, gzipped 1218
same after the round trip: true
streamed: 15390 bytes, complete true
checker.png: 198 bytes, 64x64, corner Color { r: 40, g: 40, b: 60, a: 255 }
```

## One shot

`compress` takes a `List<u8>` and a level, `decompress` returns
`List<u8> ! DecodeError`:

```bismuth
let gz = gzip.compress(bytes);              // level 6
let best = gzip.compress(bytes, 9);         // smallest, slowest
let z = zlib.compress(bytes, 1);            // fastest
let raw = deflate.compress(bytes, 6, deflate.Format.Raw);
let back = gzip.decompress(gz)?;
```

`deflate.decompress(bytes, format)` reads any of the three framings, and
`gzip.isGzip(bytes)` checks for gzip's magic bytes before you try.

Levels are zlib's: 0 only stores, 1 to 3 take the first good match, 4 to 9
look further and wait a byte to see whether a longer match starts there.
Sizes come out within a few bytes of zlib's at the same level. A gzip file
of several members (`cat a.gz b.gz`) decodes to all of them in turn.

Reading a damaged stream returns an error. It never crashes or gives
garbage. The error is `TooShort` when the data stops early and `BadData` for
anything else, including a checksum that doesn't match and bytes after the
end.

## Streams

When data comes in pieces (a socket, a large file read in blocks), feed an
`Inflater` and take its output as you go. It keeps only the last 32 KiB of
output, which is all deflate can refer back to:

```bismuth
var inf = deflate.Inflater.new(deflate.Format.Gzip);
for piece in pieces { consume(ref inf.write(piece)?); }
ref inf.finish()?;          // TooShort if the stream hasn't ended
```

`inf.done()` says whether the stream has ended, so you know when to stop
feeding it; bytes after the end, other than another gzip member, are
`BadData`. When the stream is followed by data of your own (or a trailer,
like the 00 00 ff ff of WebSocket compression), pass `keepRest` and take
what follows the end with `rest()`:

```bismuth
var inf = deflate.Inflater.new(deflate.Format.Raw, true);
let out = (ref inf.write(bytes))?;
let after = ref inf.rest();    // the input after the end of the stream
```

`Deflater` is the other direction. `write` returns whatever compressed
output is ready, often nothing for small pieces, and `finish` the rest:

```bismuth
var def = deflate.Deflater.new(deflate.Format.Zlib, 6);
for piece in pieces { send(ref def.write(piece)); }
send(ref def.finish());
```

The bytes are the same as `compress` would give for the whole input,
however it was split.

## Checksums

`deflate.crc32(bytes)` is the CRC-32 of zip, gzip and PNG, and
`deflate.adler32(bytes)` zlib's checksum. `crc32Update(crc, more)` and
`adler32Update` continue one across pieces. They are handy on their own,
for file integrity or test output.

## PNG

```bismuth
import std.gfx.image;

let sprite = image.Image.loadPng("assets/ship.png")?;   // Image ! PngError
print("{sprite.w}x{sprite.h}, top left {sprite[0, 0]}");
sprite.savePng("out/ship-copy.png")?;
```

Any PNG decodes to 8-bit RGBA: grey, RGB, palette and alpha images, bit
depths 1 to 16, transparency from `tRNS`, and interlaced files. Every
chunk's CRC is checked. 16-bit samples keep their high byte, and gamma and
colour profiles are ignored, which is what games and tools usually want.
`Image.decodePng(bytes)` decodes from memory. A `PngError` is `NotPng`,
`BadChunk(what)`, `BadCrc(chunk)`, `BadHeader`, `BadData`,
`Unsupported(chunk)` (an unknown critical chunk), `TooLarge` (over 2^28
pixels), or an `fs.IoError` from `loadPng`.

`encodePng(color = PngColor.Auto, level = 6)` writes RGB if every pixel is opaque
and RGBA otherwise (`image.PngColor.Rgb` and `Rgba` choose), filtering
each row the way libpng does by default; `level` is the deflate level.
`savePng(path, color, level)` takes the same two settings. `img.rgba()` gives the pixels as bytes and
`Image.fromRgba(w, h, bytes)` takes them back, for handing to a GPU or a C
library.

## HTTP

`std.net.http`'s client asks for gzip and decodes it, so `resp.body` is
already plain. A server handler can return `resp.gzipFor(req)`, which
gzips the body when the client accepts it. See
[Networking](Networking.md#http).
