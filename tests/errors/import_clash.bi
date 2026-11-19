// Two modules imported under the same name: one needs `as`.
import std.net.http;
import std.net.http as web;
import std.window;
import std.gfx.image;
import std.gfx.image as window;   // error: window is already imported as std.window

fn main() {}
