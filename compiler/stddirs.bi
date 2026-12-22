// stddirs: the standard library folders bic embeds. genstd.bi writes these
// into stdpack.bi, and the language server walks the same ones when it reads
// std from a checkout (mlsp/server.bi stdFiles), so the two can't drift.

// DIRS are std's top-level folders embedded with everything under them.
const DIRS = "actions audio cli collections collision core crt crypto db desktop encoding esp gamepad gfx interop io linq media net noise os rand stream sync term text time uefi uuid webview window";

// SHALLOW are std's top-level folders embedded by their own .bi files only,
// without their subfolders (ui/fonts holds the font the sources carry).
const SHALLOW = "ui";

// recursive reports whether std's top-level folder top is embedded with
// everything under it.
fn recursive(view str top) : bool { DIRS.split(" ").contains(top) }

// shallow reports whether only top's own .bi files are embedded.
fn shallow(view str top) : bool { SHALLOW.split(" ").contains(top) }

// embedded reports whether any of std's top-level folder top is embedded.
fn embedded(view str top) : bool { recursive(top) || shallow(top) }
