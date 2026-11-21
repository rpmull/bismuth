// Transport parameters (RFC 9000 18, RFC 9221 3): what each side
// declares in the quic_transport_parameters TLS extension.

const TP_ORIGINAL_DCID = 0x00;
const TP_MAX_IDLE_TIMEOUT = 0x01;
const TP_STATELESS_RESET_TOKEN = 0x02;
const TP_MAX_UDP_PAYLOAD_SIZE = 0x03;
const TP_INITIAL_MAX_DATA = 0x04;
const TP_INITIAL_MAX_STREAM_DATA_BIDI_LOCAL = 0x05;
const TP_INITIAL_MAX_STREAM_DATA_BIDI_REMOTE = 0x06;
const TP_INITIAL_MAX_STREAM_DATA_UNI = 0x07;
const TP_INITIAL_MAX_STREAMS_BIDI = 0x08;
const TP_INITIAL_MAX_STREAMS_UNI = 0x09;
const TP_ACK_DELAY_EXPONENT = 0x0a;
const TP_MAX_ACK_DELAY = 0x0b;
const TP_DISABLE_ACTIVE_MIGRATION = 0x0c;
const TP_PREFERRED_ADDRESS = 0x0d;
const TP_ACTIVE_CONNECTION_ID_LIMIT = 0x0e;
const TP_INITIAL_SCID = 0x0f;
const TP_RETRY_SCID = 0x10;
const TP_MAX_DATAGRAM_FRAME_SIZE = 0x20;

const MAX_STREAMS_LIMIT = 1152921504606846976;   // 2^60

// Params are one side's transport parameters, with RFC 9000's defaults.
struct Params {
    List<u8>? originalDcid = null;
    int maxIdleTimeout = 0;             // ms, 0: none
    List<u8>? statelessResetToken = null;
    int maxUdpPayloadSize = 65527;
    int initialMaxData = 0;
    int initialMaxStreamDataBidiLocal = 0;
    int initialMaxStreamDataBidiRemote = 0;
    int initialMaxStreamDataUni = 0;
    int initialMaxStreamsBidi = 0;
    int initialMaxStreamsUni = 0;
    int ackDelayExponent = 3;
    int maxAckDelay = 25;               // ms
    bool disableActiveMigration = false;
    int activeConnectionIdLimit = 2;
    List<u8>? initialScid = null;
    List<u8>? retryScid = null;
    int maxDatagramFrameSize = -1;      // -1: absent (no DATAGRAM frames)

    // encode writes the parameters as the extension carries them.
    fn encode(view self) : List<u8> {
        var b = tls.Buf.new();
        let od = self.originalDcid;
        if od != null { putBytesParam(ref b, TP_ORIGINAL_DCID, od); }
        if self.maxIdleTimeout > 0 { putIntParam(ref b, TP_MAX_IDLE_TIMEOUT, self.maxIdleTimeout); }
        let rt = self.statelessResetToken;
        if rt != null { putBytesParam(ref b, TP_STATELESS_RESET_TOKEN, rt); }
        if self.maxUdpPayloadSize != 65527 { putIntParam(ref b, TP_MAX_UDP_PAYLOAD_SIZE, self.maxUdpPayloadSize); }
        putIntParam(ref b, TP_INITIAL_MAX_DATA, self.initialMaxData);
        putIntParam(ref b, TP_INITIAL_MAX_STREAM_DATA_BIDI_LOCAL, self.initialMaxStreamDataBidiLocal);
        putIntParam(ref b, TP_INITIAL_MAX_STREAM_DATA_BIDI_REMOTE, self.initialMaxStreamDataBidiRemote);
        putIntParam(ref b, TP_INITIAL_MAX_STREAM_DATA_UNI, self.initialMaxStreamDataUni);
        putIntParam(ref b, TP_INITIAL_MAX_STREAMS_BIDI, self.initialMaxStreamsBidi);
        putIntParam(ref b, TP_INITIAL_MAX_STREAMS_UNI, self.initialMaxStreamsUni);
        if self.ackDelayExponent != 3 { putIntParam(ref b, TP_ACK_DELAY_EXPONENT, self.ackDelayExponent); }
        if self.maxAckDelay != 25 { putIntParam(ref b, TP_MAX_ACK_DELAY, self.maxAckDelay); }
        if self.disableActiveMigration {
            putVarint(ref b, TP_DISABLE_ACTIVE_MIGRATION);
            putVarint(ref b, 0);
        }
        if self.activeConnectionIdLimit != 2 { putIntParam(ref b, TP_ACTIVE_CONNECTION_ID_LIMIT, self.activeConnectionIdLimit); }
        let is = self.initialScid;
        if is != null { putBytesParam(ref b, TP_INITIAL_SCID, is); }
        let rs = self.retryScid;
        if rs != null { putBytesParam(ref b, TP_RETRY_SCID, rs); }
        if self.maxDatagramFrameSize >= 0 { putIntParam(ref b, TP_MAX_DATAGRAM_FRAME_SIZE, self.maxDatagramFrameSize); }
        b.toList()
    }
}

// isIntParam: the parameter's value is one variable-length integer.
fn isIntParam(int id) : bool { (id >= TP_MAX_IDLE_TIMEOUT && id <= TP_MAX_ACK_DELAY && id != TP_STATELESS_RESET_TOKEN) || id == TP_ACTIVE_CONNECTION_ID_LIMIT || id == TP_MAX_DATAGRAM_FRAME_SIZE }

fn putIntParam(ref tls.Buf b, int id, int v) {
    putVarint(ref b, id);
    putVarint(ref b, varintLen(v));
    putVarint(ref b, v);
}

fn putBytesParam(ref tls.Buf b, int id, view List<u8> v) {
    putVarint(ref b, id);
    putVarint(ref b, v.len());
    ref b.bytes(v);
}

// decodeParams reads the peer's parameters; fromServer allows the ones
// only a server sends. The error names what is wrong (a
// TRANSPORT_PARAMETER_ERROR).
fn decodeParams(view List<u8> data, bool fromServer) : Params ! str unsafe {
    var p = Params {};
    var r = tls.Rd.over(data);
    var seen = List<int>();
    while !r.isEmpty() {
        let id = getVarint(ref r);
        let len = getVarint(ref r);
        var v = ref r.sub(len);
        if r.bad { return "truncated transport parameters"; }
        // reserved and unknown identifiers are ignored, once each
        if id <= 0x20 {
            if seen.contains(id) { return "transport parameter 0x{id:x} twice"; }
            ref seen.push(id);
        }
        if id == TP_ORIGINAL_DCID || id == TP_STATELESS_RESET_TOKEN || id == TP_PREFERRED_ADDRESS || id == TP_RETRY_SCID {
            if !fromServer { return "a client sent the server-only transport parameter 0x{id:x}"; }
        }
        if id == TP_ORIGINAL_DCID {
            p.originalDcid = ref v.bytes(len);
        } else if id == TP_STATELESS_RESET_TOKEN {
            if len != 16 { return "a stateless_reset_token of {len} bytes"; }
            p.statelessResetToken = ref v.bytes(16);
        } else if id == TP_INITIAL_SCID {
            p.initialScid = ref v.bytes(len);
        } else if id == TP_RETRY_SCID {
            p.retryScid = ref v.bytes(len);
        } else if id == TP_DISABLE_ACTIVE_MIGRATION {
            if len != 0 { return "disable_active_migration with a value"; }
            p.disableActiveMigration = true;
        } else if id == TP_PREFERRED_ADDRESS {
            // IPv4 (4 + 2), IPv6 (16 + 2), a connection ID and a reset token;
            // read for its shape, not used (the client stays on its path)
            ref v.skip(24);
            let cl = ref v.get8();
            if cl == 0 || cl > 20 { return "a preferred_address with a bad connection ID"; }
            ref v.skip(cl + 16);
        } else if isIntParam(id) {
            let x = getVarint(ref v);
            if v.bad { return "a malformed transport parameter 0x{id:x}"; }
            if id == TP_MAX_IDLE_TIMEOUT { p.maxIdleTimeout = x; }
            else if id == TP_MAX_UDP_PAYLOAD_SIZE {
                if x < 1200 { return "max_udp_payload_size {x}"; }
                p.maxUdpPayloadSize = x;
            }
            else if id == TP_INITIAL_MAX_DATA { p.initialMaxData = x; }
            else if id == TP_INITIAL_MAX_STREAM_DATA_BIDI_LOCAL { p.initialMaxStreamDataBidiLocal = x; }
            else if id == TP_INITIAL_MAX_STREAM_DATA_BIDI_REMOTE { p.initialMaxStreamDataBidiRemote = x; }
            else if id == TP_INITIAL_MAX_STREAM_DATA_UNI { p.initialMaxStreamDataUni = x; }
            else if id == TP_INITIAL_MAX_STREAMS_BIDI {
                if x > MAX_STREAMS_LIMIT { return "initial_max_streams_bidi {x}"; }
                p.initialMaxStreamsBidi = x;
            }
            else if id == TP_INITIAL_MAX_STREAMS_UNI {
                if x > MAX_STREAMS_LIMIT { return "initial_max_streams_uni {x}"; }
                p.initialMaxStreamsUni = x;
            }
            else if id == TP_ACK_DELAY_EXPONENT {
                if x > 20 { return "ack_delay_exponent {x}"; }
                p.ackDelayExponent = x;
            }
            else if id == TP_MAX_ACK_DELAY {
                if x >= 16384 { return "max_ack_delay {x}"; }
                p.maxAckDelay = x;
            }
            else if id == TP_ACTIVE_CONNECTION_ID_LIMIT {
                if x < 2 { return "active_connection_id_limit {x}"; }
                p.activeConnectionIdLimit = x;
            }
            else if id == TP_MAX_DATAGRAM_FRAME_SIZE { p.maxDatagramFrameSize = x; }
        } else {
            ref v.skip(len);
        }
        if !v.done() { return "a malformed transport parameter 0x{id:x}"; }
    }
    if r.bad { return "truncated transport parameters"; }
    p
}
