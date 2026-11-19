// Standard library modules live in namespaces under std: the old flat
// names say which one to import.
import net;      // error: unknown module net (the standard library's is std.net: import std.net;)
import http;     // error: the standard library's is std.net.http
import std.io;   // error: std.io only groups other namespaces: std.io.compression.lz4, std.io.fs

fn main() {}
