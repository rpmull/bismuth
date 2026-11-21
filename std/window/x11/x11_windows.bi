// x11 on Windows: there is no X server to talk to, so open returns
// X11Error.Unsupported. The types and pixel conversions are x11.bi's.

struct XState {
    int rc;
    u32 root;
    int width;
    int height;
    int depth;
    bool shmOk;
    bool testOk;
    bool fixesOk;
}

fn sysOpen(view Options opts) : *XState ! X11Error { X11Error.Unsupported("X11 on this OS") }

fn sysConn(*XState s) : *u8 unsafe { mem.null<u8>() }

fn sysRefreshSize(*XState s) : void ! X11Error { X11Error.Unsupported("X11 on this OS") }

fn sysCapture(*XState s, int x, int y, int w, int h, *u8 dst, bool bgra) : void ! X11Error { X11Error.Unsupported("X11 on this OS") }

fn sysFake(*XState s, int kind, int detail, int x, int y) : void ! X11Error { X11Error.Unsupported("X11 on this OS") }

fn sysKeycodeOf(*XState s, u32 keysym) : int? { null }

fn sysRefreshKeymap(*XState s) {}

fn sysPointer(*XState s) : (int, int, int) ! X11Error { X11Error.Unsupported("X11 on this OS") }

fn sysKeyDown(*XState s, int keycode) : bool ! X11Error { X11Error.Unsupported("X11 on this OS") }

fn sysCursor(*XState s) : Cursor ! X11Error { X11Error.Unsupported("X11 on this OS") }

fn sysSync(*XState s) : void ! X11Error { X11Error.Unsupported("X11 on this OS") }

fn sysClose(*XState s) {}
