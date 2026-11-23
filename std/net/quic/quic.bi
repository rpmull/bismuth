// quic: QUIC version 1 (RFC 9000, 9001, 9002) over net's UDP sockets,
// with unreliable datagrams (RFC 9221), written in Bismuth on std.net.tls
// and std.crypto: no library is loaded.
//
//   let conn = await quic.connect("example.com:443", { tls: { alpn: ["h3"] } })?;
//   let s = await conn.openStream()?;
//   await s.writeAll("hello".bytes())?;
//   await s.finish()?;
//   let reply = await s.readAll()?;
//
//   let ep = quic.listen(":4433", { tls: tls.serverConfig("cert.pem", "key.pem")?, alpn: ["echo"] })?;
//   loop {
//       let c = await ep.accept()?;
//       spawn serveConnection(c);
//   }
//
// An Endpoint owns a UDP socket and a task that receives its datagrams,
// hands each to its connection and runs their timers; a client endpoint
// can make many connections, a server one accepts them. A Connection
// opens and accepts bidirectional and unidirectional streams and sends
// and receives datagrams; a Stream reads and writes with flow control.
// Every call waits like a socket's (cancellable, with timeouts).
//
// The protocol: Initial, Handshake and 1-RTT packets with header
// protection, coalesced in datagrams; TLS 1.3 in CRYPTO frames; version
// negotiation; Retry (a server can require the client to prove its
// address); transport parameters; connection IDs (issued, retired,
// stateless reset tokens); streams with stream and connection flow
// control; ACKs, loss detection and RTT estimation per RFC 9002 with
// pluggable congestion control (congestion.bi: a Controller, NewReno by
// default), pacing and a probe timeout; key updates; path
// MTU probing up to 1452 bytes; idle timeout; CONNECTION_CLOSE. Not
// supported: 0-RTT, session resumption, connection migration by the
// client (a server follows a client's new address), ECN, CUBIC.

import std.net;
import std.net.tls;
import std.crypto;
import std.crypto.x509;
import std.time;
import std.collections;

// QuicError is what QUIC calls fail with.
enum QuicError {
    Timeout,                          // a wait ran out
    Cancelled,                        // the waiting task was cancelled
    Closed,                           // this side closed the connection (or stream)
    IdleTimeout,                      // the connection went silent for its idle timeout
    Refused(str reason),              // no QUIC version in common, or the server refused
    ConnectionClosed(int code, str reason),    // the peer closed it with a transport error
    ApplicationClosed(int code, str reason),   // the peer's application closed it
    Transport(int code, str reason),  // this side found a protocol error and closed
    StreamReset(int code),            // the peer reset the stream (RESET_STREAM)
    StopSending(int code),            // the peer no longer reads the stream (STOP_SENDING)
    StreamLimit,                      // no stream can be opened now (the peer's limit)
    TooLarge,                         // a datagram larger than the peer accepts
    Unsupported(str what),            // the peer does not support it (DATAGRAM frames)
    Tls(str message),                 // the handshake failed
    Io(str message),
    BadAddress(str addr),
}

impl QuicError {
    fn message(view self) : str {
        match self {
            Timeout => "timed out",
            Cancelled => "cancelled",
            Closed => "closed",
            IdleTimeout => "idle timeout",
            Refused(r) => "refused: {r}",
            ConnectionClosed(c, r) => "closed by the peer: {errorName(c)}{reasonOf(r)}",
            ApplicationClosed(c, r) => "closed by the peer's application: code {c}{reasonOf(r)}",
            Transport(c, r) => "{errorName(c)}{reasonOf(r)}",
            StreamReset(c) => "stream reset by the peer: code {c}",
            StopSending(c) => "the peer stopped reading the stream: code {c}",
            StreamLimit => "the peer's stream limit is reached",
            TooLarge => "datagram too large",
            Unsupported(w) => "not supported by the peer: {w}",
            Tls(m) => "tls: {m}",
            Io(m) => m,
            BadAddress(a) => "bad address {a}",
        }
    }
}

fn reasonOf(str r) : str { r == "" ? "" : " ({r})" }

fn fromNet(net.NetError e) : QuicError {
    match e {
        BadAddress(a) => QuicError.BadAddress(a),
        NotFound(h) => QuicError.BadAddress(h),
        Timeout => QuicError.Timeout,
        Cancelled => QuicError.Cancelled,
        Closed => QuicError.Closed,
        Tls(m) => QuicError.Tls(m),
        Io(m) => QuicError.Io(m),
        _ => QuicError.Io("{e}"),
    }
}

// Transport error codes (RFC 9000 20.1).
const NO_ERROR = 0x0;
const INTERNAL_ERROR = 0x1;
const CONNECTION_REFUSED = 0x2;
const FLOW_CONTROL_ERROR = 0x3;
const STREAM_LIMIT_ERROR = 0x4;
const STREAM_STATE_ERROR = 0x5;
const FINAL_SIZE_ERROR = 0x6;
const FRAME_ENCODING_ERROR = 0x7;
const TRANSPORT_PARAMETER_ERROR = 0x8;
const CONNECTION_ID_LIMIT_ERROR = 0x9;
const PROTOCOL_VIOLATION = 0xa;
const INVALID_TOKEN = 0xb;
const APPLICATION_ERROR = 0xc;
const CRYPTO_BUFFER_EXCEEDED = 0xd;
const KEY_UPDATE_ERROR = 0xe;
const AEAD_LIMIT_REACHED = 0xf;
const NO_VIABLE_PATH = 0x10;
const CRYPTO_ERROR = 0x100;

// errorName is a transport error code's RFC name.
fn errorName(int code) : str {
    if code >= 0x100 && code <= 0x1ff { return "CRYPTO_ERROR ({tls.alertName(code - 0x100)})"; }
    match code {
        0x0 => "NO_ERROR",
        0x1 => "INTERNAL_ERROR",
        0x2 => "CONNECTION_REFUSED",
        0x3 => "FLOW_CONTROL_ERROR",
        0x4 => "STREAM_LIMIT_ERROR",
        0x5 => "STREAM_STATE_ERROR",
        0x6 => "FINAL_SIZE_ERROR",
        0x7 => "FRAME_ENCODING_ERROR",
        0x8 => "TRANSPORT_PARAMETER_ERROR",
        0x9 => "CONNECTION_ID_LIMIT_ERROR",
        0xa => "PROTOCOL_VIOLATION",
        0xb => "INVALID_TOKEN",
        0xc => "APPLICATION_ERROR",
        0xd => "CRYPTO_BUFFER_EXCEEDED",
        0xe => "KEY_UPDATE_ERROR",
        0xf => "AEAD_LIMIT_REACHED",
        0x10 => "NO_VIABLE_PATH",
        _ => "error 0x{code:x}",
    }
}
