// Mappings in SDL's GameControllerDB text format, which say how a raw
// device's numbered buttons, axes and hats make up the standard layout:
//
//     030000004c050000c405000011810000,PS4 Controller,a:b0,b:b1,...,lefttrigger:a2,leftx:a0,platform:Linux,
//
// The first field is the model's GUID, the second its name, then
// target:source pairs. A source is bN (button N), aN (axis N; +aN or -aN
// for one half of it, aN~ inverted) or hH.M (hat H, direction mask M: 1
// up, 2 right, 4 down, 8 left). An axis target can take a + or - prefix to
// be driven in one direction only. Unknown targets (touchpad, paddle1,
// misc1, ...) are skipped, as there is no place for them in the layout.

const SRC_BUTTON = 0;
const SRC_AXIS = 1;
const SRC_HAT = 2;

const DST_BUTTON = 0;
const DST_AXIS = 1;

struct Binding {
    int src;         // SRC_BUTTON, SRC_AXIS or SRC_HAT
    int index;       // the device's button, axis or hat number
    int half;        // an axis source: 0 whole, 1 positive half, -1 negative half; a hat: its direction mask
    bool invert;     // an axis source with ~
    int dst;         // DST_BUTTON or DST_AXIS
    int target;      // Button.index() or Axis.index()
    int dhalf;       // an axis target: 0 whole, 1 or -1 one direction only

    // str writes the binding back in the mapping format.
    fn str(view self) : str {
        let d = self.dst == DST_BUTTON ? buttonName(self.target) : axisName(self.target);
        let dp = self.dhalf > 0 ? "+" : (self.dhalf < 0 ? "-" : "");
        let s = match self.src {
            0 => "b{self.index}",
            1 => "{self.half > 0 ? "+" : (self.half < 0 ? "-" : "")}a{self.index}{self.invert ? "~" : ""}",
            _ => "h{self.index}.{self.half}",
        };
        "{dp}{d}:{s}"
    }
}

struct Mapping {
    str guid;            // 32 lowercase hex digits
    str name;
    str platform;        // "Linux", "Windows", "Mac OS X", or "" for any
    List<Binding> binds;

    // str writes the mapping back as one line of the format.
    fn str(view self) : str {
        var b = StrBuf.new();
        ref b.write(self.guid);
        ref b.write(",");
        ref b.write(self.name);
        ref b.write(",");
        for x in self.binds {
            ref b.write(x.str());
            ref b.write(",");
        }
        if self.platform != "" {
            ref b.write("platform:");
            ref b.write(self.platform);
            ref b.write(",");
        }
        ref b.take()
    }
}

fn buttonName(int i) : str {
    match i {
        0 => "a", 1 => "b", 2 => "x", 3 => "y", 4 => "back", 5 => "guide", 6 => "start",
        7 => "leftstick", 8 => "rightstick", 9 => "leftshoulder", 10 => "rightshoulder",
        11 => "dpup", 12 => "dpdown", 13 => "dpleft", _ => "dpright",
    }
}

fn axisName(int i) : str {
    match i {
        0 => "leftx", 1 => "lefty", 2 => "rightx", 3 => "righty", 4 => "lefttrigger", _ => "righttrigger",
    }
}

// targetOf finds a target name: (DST_BUTTON or DST_AXIS, index), or
// (-1, -1) for a name outside the standard layout.
fn targetOf(str n) : (int, int) {
    for i in 0..BUTTONS { if buttonName(i) == n { return (DST_BUTTON, i); } }
    for i in 0..AXES { if axisName(i) == n { return (DST_AXIS, i); } }
    (-1, -1)
}

fn isHex(u8 c) : bool { (c >= 48 && c <= 57) || (c >= 97 && c <= 102) || (c >= 65 && c <= 70) }

// digits parses a non-negative decimal number filling all of s, or -1.
fn digits(str s) : int {
    if s.len() == 0 || s.len() > 6 { return -1; }
    var n = 0;
    for i in 0..s.len() {
        let c = s.byteAt(i);
        if c < 48 || c > 57 { return -1; }
        n = n * 10 + int(c - 48);
    }
    n
}

fn badMapping(str why, str field) : GamepadError { GamepadError.BadMapping("{why}: \"{field}\"") }

// parseMapping reads one line of a GameControllerDB file.
fn parseMapping(str line) : Mapping ! GamepadError {
    let fields = line.trim().split(",");
    if fields.len() < 2 { return GamepadError.BadMapping("a mapping needs a GUID and a name"); }
    let guid = fields[0].trim().toLower();
    if guid.len() != 32 { return badMapping("a GUID is 32 hex digits", guid); }
    for i in 0..32 {
        if !isHex(guid.byteAt(i)) { return badMapping("a GUID is 32 hex digits", guid); }
    }
    var m = Mapping { guid: guid, name: fields[1].trim(), platform: "", binds: List<Binding>() };
    for k in 2..fields.len() {
        let f = fields[k].trim();
        if f == "" { continue; }
        let colon = f.find(":");
        if colon == null { return badMapping("expected target:source", f); }
        var key = f.sub(0, colon);
        let val = f.sub(colon + 1, f.len());
        if key == "platform" {
            m.platform = val;
            continue;
        }
        var dhalf = 0;
        if key.startsWith("+") || key.startsWith("-") {
            dhalf = key.startsWith("+") ? 1 : -1;
            key = key.sub(1, key.len());
        }
        let (dst, target) = targetOf(key);
        if dst < 0 { continue; }
        if dhalf != 0 && dst != DST_AXIS { return badMapping("only an axis can be driven in one direction", f); }
        var b = Binding { src: 0, index: 0, half: 0, invert: false, dst: dst, target: target, dhalf: dhalf };
        var v = val;
        if v.startsWith("+") || v.startsWith("-") {
            b.half = v.startsWith("+") ? 1 : -1;
            v = v.sub(1, v.len());
        }
        if v.endsWith("~") {
            b.invert = true;
            v = v.sub(0, v.len() - 1);
        }
        if v.startsWith("a") {
            b.src = SRC_AXIS;
            b.index = digits(v.sub(1, v.len()));
        } else if v.startsWith("b") && b.half == 0 && !b.invert {
            b.src = SRC_BUTTON;
            b.index = digits(v.sub(1, v.len()));
        } else if v.startsWith("h") && b.half == 0 && !b.invert {
            b.src = SRC_HAT;
            let dot = v.find(".");
            if dot == null { return badMapping("a hat is hH.M", f); }
            b.index = digits(v.sub(1, dot));
            b.half = digits(v.sub(dot + 1, v.len()));
            if b.half < 1 || b.half > 15 { return badMapping("a hat direction is a mask of 1 (up), 2, 4 and 8 (left)", f); }
        } else {
            return badMapping("a source is bN, aN, +aN, -aN, aN~ or hH.M", f);
        }
        if b.index < 0 || b.index > 1023 { return badMapping("expected a number after a, b or h", f); }
        ref m.binds.push(b);
    }
    m
}

// addMappingText parses GameControllerDB lines into out, skipping blank
// lines, # comments and other platforms' lines. strict makes a line that
// does not parse an error; otherwise it is skipped.
fn addMappingText(ref List<Mapping> out, str text, bool strict) : int ! GamepadError {
    var n = 0;
    for raw in text.split("\n") {
        let line = raw.trim();
        if line == "" || line.startsWith("#") { continue; }
        match parseMapping(line) {
            Ok(m) => {
                if m.platform == "" || m.platform == PLATFORM {
                    ref out.push(m);
                    n += 1;
                }
            },
            Err(e) => if strict { return e; },
        }
    }
    n
}

// guidKey is the part of a GUID that has to match: SDL 2.0.16 and later
// put a CRC of the name in bytes 2-3, which old database lines lack, so
// it is left out; without the version (bytes 12-13) when anyVersion.
fn guidKey(str g, bool anyVersion) : str {
    let head = g.sub(0, 4);
    let mid = g.sub(8, 24);
    let ver = anyVersion ? "" : g.sub(24, 28);
    "{head}{mid}{ver}{g.sub(28, 32)}"
}

// findMapping picks the mapping for a pad's GUID: an exact match among the
// program's mappings and then the built-in ones, else a line for the same
// model whose version is 0 (any version), as SDL does.
fn findMapping(view List<Mapping> user, str guid) : Mapping? {
    let exact = guidKey(guid, false);
    for m in user { if guidKey(m.guid, false) == exact { return m; } }
    let lines = builtinMappings();
    for line in lines {
        if line.len() > 32 && guidKey(line.sub(0, 32), false) == exact {
            match parseMapping(line) {
                Ok(m) => { return m; },
                Err(e) => {},
            }
        }
    }
    let loose = guidKey(guid, true);
    for m in user {
        if m.guid.sub(24, 28) == "0000" && guidKey(m.guid, true) == loose { return m; }
    }
    for line in lines {
        if line.len() > 32 && line.sub(24, 28) == "0000" && guidKey(line.sub(0, 32), true) == loose {
            match parseMapping(line) {
                Ok(m) => { return m; },
                Err(e) => {},
            }
        }
    }
    null
}
