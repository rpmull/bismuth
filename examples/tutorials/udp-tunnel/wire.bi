// wire.bi: the frame both ends of the tunnel speak. Nothing here does
// I/O; it turns frames into bytes and bytes into frames.

const MAGIC = 0xB17E;
const VERSION = 1;

// The kinds of frame, as they appear on the wire.
const KIND_DATA = 1;     // a client's datagram, either way
const KIND_CLOSE = 2;    // the entry forgot this session

// Header is the first six bytes of every frame, big-endian.
struct Header packed(be) {
    u16 magic;
    u8  version;
    u8  kind;
    u16 session;
}

comptime assert sizeof(Header) == 6;

enum FrameKind { Data, Close }

// Frame is a decoded frame: what the rest of the program works with.
struct Frame {
    FrameKind kind;
    u16 session;
    List<u8> payload = List<u8>();
}

enum WireError {
    TooShort(int len),
    BadMagic(u16 got),
    BadVersion(u8 got),
    BadKind(u8 got),
}

fn data(u16 session, List<u8> payload) : Frame {
    Frame { kind: .Data, session: session, payload: payload }
}

fn close(u16 session) : Frame {
    Frame { kind: .Close, session: session }
}

fn encode(view Frame f) : List<u8> {
    let kind = match f.kind {
        Data => u8(KIND_DATA),
        Close => u8(KIND_CLOSE),
    };
    let h = Header { magic: u16(MAGIC), version: u8(VERSION), kind: kind, session: f.session };
    var out = List<u8>.withCapacity(sizeof(Header) + f.payload.len());
    for b in h.bytes() { ref out.push(b); }
    ref out.append(f.payload);
    out
}

fn decode(view List<u8> bytes) : Frame ! WireError {
    if bytes.len() < sizeof(Header) { return WireError.TooShort(bytes.len()); }
    let h = Header.fromBytes(bytes).expect("length checked above");
    if h.magic != u16(MAGIC) { return WireError.BadMagic(h.magic); }
    if h.version != u8(VERSION) { return WireError.BadVersion(h.version); }
    let kind = match h.kind {
        KIND_DATA => FrameKind.Data,
        KIND_CLOSE => FrameKind.Close,
        _ => { return WireError.BadKind(h.kind); },
    };
    Frame { kind: kind, session: h.session, payload: bytes.sub(sizeof(Header), bytes.len()).toList() }
}
