// zlib: the zlib format (RFC 1950), deflate data with a 2-byte header and
// an Adler-32 trailer, as PNG and many network protocols use it.
//
//   let packed = zlib.compress(data);
//   let back = zlib.decompress(packed)?;
//
// The work is done by std.io.compression.deflate, which also has the
// streaming Inflater and Deflater (with deflate.Format.Zlib).

import std.io.compression.deflate;

// compress compresses data at level 0 (stored) to 9 (smallest).
fn compress(view List<u8> data, int level = 6) : List<u8> { deflate.compress(data, level, deflate.Format.Zlib) }

// decompress decodes one zlib stream, checking its Adler-32.
fn decompress(view List<u8> data) : List<u8> ! DecodeError { deflate.decompress(data, deflate.Format.Zlib) }
