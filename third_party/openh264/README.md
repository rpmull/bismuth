# OpenH264 2.7.0, the encoder

The H.264 encoder of Cisco's OpenH264 (https://github.com/cisco/openh264),
version 2.7.0 (upstream commit `1bca62311e447fd9c39fc93de2c4b96cd5ce971c`),
under the BSD 2-clause license in `LICENSE`. Only what the encoder needs is
here: `codec/api`, `codec/common` (inc, src), `codec/processing` (interface
and the C++ sources) and `codec/encoder` (core and plus), without the
assembly, the decoder, the console programs and the Windows DLL entry.

bic builds it for programs that use std.media.h264 and links it into them:
the recipe `openh264` in `compiler/cbuild.bi` compiles `sources.txt`'s files
with the build machine's C++ compiler (`-O2 -fPIC -fno-exceptions -fno-rtti
-fno-strict-aliasing`, no assembly) and `bic_cxxrt.c`, which is ours: the
few C++ runtime functions the encoder calls (operator new and delete, the
guards of function-local statics), so no libstdc++ is linked. For Windows
the compiler is one for `x86_64-windows-gnu` (zig c++, or mingw-w64's g++:
the GNU C++ ABI that `bic_cxxrt.c` implements), and `bic_cxxrt.c` also
provides `gettimeofday`. bic carries `bic_cxxrt.c` inside itself
(`core.includeStr` in `cbuild.bi`) and compiles that copy, so the one here
only marks the directory and an older install's copy is never built.

These sources came from the `openh264-sys2` 0.9.10 crate on crates.io,
whose `upstream/` directory is the upstream tree at that commit (github.com
was not reachable from the machine that vendored them). To update, copy the
same directories from a newer upstream release and regenerate
`sources.txt`:

    (cd third_party/openh264 && find codec -name '*.cpp' | sort) >> sources.txt
