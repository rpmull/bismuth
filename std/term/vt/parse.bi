// Machine: the escape-sequence parser, Paul Williams' DEC ANSI state
// machine (https://vt100.net/emu/dec_ansi_parser) with xterm's additions:
// UTF-8 text in the ground state, BEL ending an OSC string, and colon
// subparameters (SGR 38:2::r:g:b) kept apart from semicolon parameters.
//
// It takes one byte at a time and keeps its state between calls, so input
// may be split anywhere, inside a UTF-8 character or an escape sequence.
// step returns what the byte completed; the collected parameters,
// intermediates and string stay readable until the next step. Nothing is
// allocated per byte: parameters live in a fixed array, and the OSC buffer
// is reused.
//
//   var m = vt.Machine.new();
//   for b in bytes {
//       loop {
//           let a = ref m.step(b);
//           if a == vt.Action.Csi && m.final() == 109 { ... SGR, m.param(0, 0) ... }
//           if !m.again() { break; }
//       }
//   }
//
// Raw 8-bit C1 controls (0x80-0x9F) are not recognised, as in xterm's and
// most terminals' UTF-8 mode: in text they are UTF-8 continuation bytes.

// Action is what a step completed.
enum Action {
    None,        // nothing yet
    Print,       // ch() is a character to show (U+FFFD for bytes that are not UTF-8)
    Execute,     // final() is a C0 control (BEL, BS, HT, LF, CR, ...)
    Esc,         // ESC intermediates() final()
    Csi,         // CSI prefix() params intermediates() final()
    Osc,         // OSC oscData() terminated by BEL or ST
    DcsHook,     // DCS prefix() params intermediates() final() starts a string
    DcsPut,      // final() is the next byte of the DCS string
    DcsUnhook,   // the DCS string ended (ST, or cancelled by CAN/SUB)
}

const MAX_PARAMS = 32;
const MAX_PARAM_VALUE = 65535;
const MAX_OSC = 8192;

// states
const S_GROUND = 0;
const S_ESCAPE = 1;
const S_ESC_INTER = 2;
const S_CSI_ENTRY = 3;
const S_CSI_PARAM = 4;
const S_CSI_INTER = 5;
const S_CSI_IGNORE = 6;
const S_DCS_ENTRY = 7;
const S_DCS_PARAM = 8;
const S_DCS_INTER = 9;
const S_DCS_PASS = 10;
const S_DCS_IGNORE = 11;
const S_OSC = 12;
const S_SOS = 13;   // SOS, PM and APC strings, ignored

struct Machine {
    priv int st = 0;
    // UTF-8 decoding in the ground state (the WHATWG decoder)
    priv u32 cp = 0;
    priv int need = 0;
    priv int lo = 0x80;
    priv int hi = 0xBF;
    priv bool redo = false;
    priv u32 ch = 0;
    // parameters: vals[0..nparams), bit i of subs when value i followed a ':'
    priv [32]i32 vals = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
    priv u32 subs = 0;
    priv int nparams = 0;
    priv int cur = 0;
    priv bool started = false;
    priv bool nextSub = false;
    priv u8 pfx = 0;
    priv u8 inter0 = 0;
    priv u8 inter1 = 0;
    priv int ninter = 0;
    priv u8 fin = 0;
    priv List<u8> osc = List<u8>();
}

impl Machine {
    fn new() : Machine { Machine { } }

    // state is the current state (0 is ground: plain text).
    fn state(view self) : int { self.st }
    // inGround reports whether the machine is between sequences and characters.
    fn inGround(view self) : bool { self.st == S_GROUND && self.need == 0 }

    // again reports whether the last step must be repeated with the same
    // byte: a byte that broke off a UTF-8 sequence printed U+FFFD and still
    // has to be read as itself.
    fn again(view self) : bool { self.redo }

    fn ch(view self) : u32 { self.ch }
    fn final(view self) : u8 { self.fin }
    // prefix is the private marker of a CSI or DCS (one of < = > ?), or 0.
    fn prefix(view self) : u8 { self.pfx }
    fn intermediateCount(view self) : int { self.ninter }
    // intermediate is intermediate byte i (0 or 1), or 0. A sequence with
    // more than two is reported with intermediateCount 3.
    fn intermediate(view self, int i) : u8 { i == 0 ? self.inter0 : i == 1 ? self.inter1 : u8(0) }
    fn paramCount(view self) : int { self.nparams }
    // rawParam is parameter i as written, 0 when it is missing or empty.
    fn rawParam(view self, int i) : int {
        if i < 0 || i >= self.nparams { return 0; }
        int(self.vals[i])
    }
    // param is parameter i, or dflt when it is missing or 0 (CSI's default).
    fn param(view self, int i, int dflt) : int {
        let v = self.rawParam(i);
        v == 0 ? dflt : v
    }
    // isSub reports whether parameter i followed a ':' (a subparameter of
    // the one before it).
    fn isSub(view self, int i) : bool {
        if i <= 0 || i >= self.nparams { return false; }
        (self.subs >> u32(i)) & 1 != 0
    }
    // oscData is the body of the last OSC string (at most 8 KiB are kept).
    fn oscData(view self) : Slice<u8> { self.osc.asSlice() }

    // reset puts the machine back in the ground state.
    fn reset(ref self) {
        self.st = S_GROUND;
        self.need = 0;
        self.redo = false;
        ref self.clear();
    }

    priv fn clear(ref self) {
        self.nparams = 0;
        self.subs = 0;
        self.cur = 0;
        self.started = false;
        self.nextSub = false;
        self.pfx = 0;
        self.inter0 = 0;
        self.inter1 = 0;
        self.ninter = 0;
    }

    priv fn collect(ref self, u8 b) {
        if self.ninter == 0 {
            self.inter0 = b;
        } else if self.ninter == 1 {
            self.inter1 = b;
        }
        if self.ninter < 3 { self.ninter += 1; }
    }

    priv fn digit(ref self, int c) {
        self.started = true;
        let v = self.cur * 10 + (c - 48);
        self.cur = v > MAX_PARAM_VALUE ? MAX_PARAM_VALUE : v;
    }

    // separator ends the parameter being read at ';' or ':'.
    priv fn separator(ref self, int c) {
        self.started = true;
        ref self.pushParam();
        self.nextSub = c == 58;
    }

    priv fn pushParam(ref self) {
        if self.nparams < MAX_PARAMS {
            self.vals[self.nparams] = i32(self.cur);
            if self.nextSub { self.subs = self.subs | (u32(1) << u32(self.nparams)); }
            self.nparams += 1;
        }
        self.cur = 0;
        self.nextSub = false;
    }

    priv fn endParams(ref self) {
        if self.started { ref self.pushParam(); }
    }

    // step feeds one byte and returns what it completed.
    fn step(ref self, u8 b) : Action {
        self.redo = false;
        let c = int(b);
        if self.st == S_GROUND {
            if self.need > 0 || c >= 0x80 { return ref self.utf8(c); }
            if c >= 0x20 {
                if c == 0x7F { return Action.None; }
                self.ch = u32(c);
                return Action.Print;
            }
            if c == 0x1B {
                self.st = S_ESCAPE;
                ref self.clear();
                return Action.None;
            }
            self.fin = b;
            return Action.Execute;
        }
        // CAN and SUB cancel any sequence; ESC starts a new one
        if c == 0x18 || c == 0x1A {
            let was = self.st;
            self.st = S_GROUND;
            self.fin = b;
            if was == S_DCS_PASS { return Action.DcsUnhook; }
            return Action.Execute;
        }
        if c == 0x1B {
            let was = self.st;
            self.st = S_ESCAPE;
            ref self.clear();
            if was == S_OSC { return Action.Osc; }
            if was == S_DCS_PASS { return Action.DcsUnhook; }
            return Action.None;
        }
        if self.st == S_ESCAPE {
            if c < 0x20 {
                self.fin = b;
                return Action.Execute;
            }
            if c < 0x30 {
                ref self.collect(b);
                self.st = S_ESC_INTER;
                return Action.None;
            }
            if c == 0x5B {
                self.st = S_CSI_ENTRY;
                return Action.None;
            }
            if c == 0x5D {
                self.st = S_OSC;
                ref self.osc.clear();
                return Action.None;
            }
            if c == 0x50 {
                self.st = S_DCS_ENTRY;
                return Action.None;
            }
            if c == 0x58 || c == 0x5E || c == 0x5F {
                self.st = S_SOS;
                return Action.None;
            }
            if c < 0x7F {
                self.fin = b;
                self.st = S_GROUND;
                return Action.Esc;
            }
            return Action.None;
        }
        if self.st == S_ESC_INTER {
            if c < 0x20 {
                self.fin = b;
                return Action.Execute;
            }
            if c < 0x30 {
                ref self.collect(b);
                return Action.None;
            }
            if c < 0x7F {
                self.fin = b;
                self.st = S_GROUND;
                return Action.Esc;
            }
            return Action.None;
        }
        if self.st == S_CSI_ENTRY || self.st == S_CSI_PARAM {
            if c >= 0x30 && c <= 0x39 {
                ref self.digit(c);
                self.st = S_CSI_PARAM;
                return Action.None;
            }
            if c == 0x3B || c == 0x3A {
                ref self.separator(c);
                self.st = S_CSI_PARAM;
                return Action.None;
            }
            if c >= 0x40 && c < 0x7F {
                ref self.endParams();
                self.fin = b;
                self.st = S_GROUND;
                return Action.Csi;
            }
            if c < 0x20 {
                self.fin = b;
                return Action.Execute;
            }
            if c < 0x30 {
                ref self.collect(b);
                self.st = S_CSI_INTER;
                return Action.None;
            }
            if c >= 0x3C && c <= 0x3F {
                // a private marker leads; anywhere else it spoils the sequence
                if self.st == S_CSI_ENTRY {
                    self.pfx = b;
                    self.st = S_CSI_PARAM;
                } else {
                    self.st = S_CSI_IGNORE;
                }
            }
            return Action.None;
        }
        if self.st == S_CSI_INTER {
            if c >= 0x40 && c < 0x7F {
                ref self.endParams();
                self.fin = b;
                self.st = S_GROUND;
                return Action.Csi;
            }
            if c < 0x20 {
                self.fin = b;
                return Action.Execute;
            }
            if c < 0x30 {
                ref self.collect(b);
            } else if c < 0x40 {
                self.st = S_CSI_IGNORE;
            }
            return Action.None;
        }
        if self.st == S_CSI_IGNORE {
            if c < 0x20 {
                self.fin = b;
                return Action.Execute;
            }
            if c >= 0x40 && c < 0x7F { self.st = S_GROUND; }
            return Action.None;
        }
        if self.st == S_DCS_ENTRY || self.st == S_DCS_PARAM {
            if c >= 0x30 && c <= 0x39 {
                ref self.digit(c);
                self.st = S_DCS_PARAM;
            } else if c == 0x3B || c == 0x3A {
                ref self.separator(c);
                self.st = S_DCS_PARAM;
            } else if c >= 0x40 && c < 0x7F {
                ref self.endParams();
                self.fin = b;
                self.st = S_DCS_PASS;
                return Action.DcsHook;
            } else if c >= 0x20 && c < 0x30 {
                ref self.collect(b);
                self.st = S_DCS_INTER;
            } else if c >= 0x3C && c <= 0x3F {
                if self.st == S_DCS_ENTRY {
                    self.pfx = b;
                    self.st = S_DCS_PARAM;
                } else {
                    self.st = S_DCS_IGNORE;
                }
            }
            return Action.None;
        }
        if self.st == S_DCS_INTER {
            if c >= 0x40 && c < 0x7F {
                ref self.endParams();
                self.fin = b;
                self.st = S_DCS_PASS;
                return Action.DcsHook;
            }
            if c >= 0x20 && c < 0x30 {
                ref self.collect(b);
            } else if c >= 0x30 && c < 0x40 {
                self.st = S_DCS_IGNORE;
            }
            return Action.None;
        }
        if self.st == S_DCS_PASS {
            if c == 0x7F { return Action.None; }
            self.fin = b;
            return Action.DcsPut;
        }
        if self.st == S_OSC {
            if c == 0x07 {
                self.st = S_GROUND;
                return Action.Osc;
            }
            if c >= 0x20 && self.osc.len() < MAX_OSC { ref self.osc.push(b); }
            return Action.None;
        }
        Action.None
    }

    // utf8 takes a byte of a UTF-8 sequence in the ground state.
    priv fn utf8(ref self, int c) : Action {
        if self.need == 0 {
            if c >= 0xC2 && c <= 0xDF {
                self.need = 1;
                self.cp = u32(c & 0x1F);
            } else if c >= 0xE0 && c <= 0xEF {
                if c == 0xE0 { self.lo = 0xA0; }
                if c == 0xED { self.hi = 0x9F; }
                self.need = 2;
                self.cp = u32(c & 0x0F);
            } else if c >= 0xF0 && c <= 0xF4 {
                if c == 0xF0 { self.lo = 0x90; }
                if c == 0xF4 { self.hi = 0x8F; }
                self.need = 3;
                self.cp = u32(c & 0x07);
            } else {
                self.ch = 0xFFFD;
                return Action.Print;
            }
            return Action.None;
        }
        if c < self.lo || c > self.hi {
            // the sequence is cut short: U+FFFD for it, then this byte again
            self.need = 0;
            self.lo = 0x80;
            self.hi = 0xBF;
            self.redo = true;
            self.ch = 0xFFFD;
            return Action.Print;
        }
        self.lo = 0x80;
        self.hi = 0xBF;
        self.cp = (self.cp << 6) | u32(c & 0x3F);
        self.need -= 1;
        if self.need > 0 { return Action.None; }
        self.ch = self.cp;
        Action.Print
    }
}
