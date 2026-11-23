// gzip: the gzip file format (RFC 1952), deflate data with a header and a
// CRC-32 and size trailer, as .gz files and HTTP's Content-Encoding use it.
//
//   let gz = gzip.compress(data);
//   let back = gzip.decompress(gz)?;
//
// The work is done by std.io.compression.deflate, which also has the
// streaming Inflater and Deflater (with deflate.Format.Gzip).

import std.io.compression.deflate;

// compress writes one gzip member: no file name, modification time 0 and
// OS "unknown", so the same input gives the same bytes on every system.
fn compress(view List<u8> data, int level = 6) : List<u8> { deflate.compress(data, level, deflate.Format.Gzip) }

// decompress decodes a gzip file, every member of it, checking each CRC-32
// and size.
fn decompress(view List<u8> data) : List<u8> ! DecodeError { deflate.decompress(data, deflate.Format.Gzip) }

// isGzip reports whether data starts like a gzip member.
fn isGzip(view List<u8> data) : bool { data.len >= 3 && data[0] == 0x1f && data[1] == 0x8b && data[2] == 8 }

// decompressMax decodes like decompress but gives null, without decoding
// further, once the output would pass limit bytes (a bound for untrusted
// .gz files).
fn decompressMax(view List<u8> data, int limit) : List<u8>? ! DecodeError { deflate.decompressMax(data.asSlice(), limit, deflate.Format.Gzip) }
