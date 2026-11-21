// ssh: SSH-2 clients and servers (RFC 4251-4254), written in Bismuth on
// std.crypto and std.net: no OpenSSL or libssh.
//
//   let c = await ssh.connect("host:22", ssh.Config {})?;   // host key checked against ~/.ssh/known_hosts
//   let auth = await c.authPublicKey("ryan", ssh.PrivateKey.load("/home/ryan/.ssh/id_ed25519")?)?;
//   let out = await c.exec("uname -a")?;                   // stdout, stderr, status
//   var ch = await c.openSession()?;                        // or a terminal:
//   await ch.requestPty("xterm-256color", 80, 24)?;
//   await ch.shell()?;
//   await ch.writeText("ls\n")?;
//   let n = await ch.read(ref buf)?;
//
// Key exchange: curve25519-sha256 (and @libssh.org), ecdh-sha2-nistp256,
// with OpenSSH's strict key exchange (the Terrapin fix). Host keys:
// ssh-ed25519, ecdsa-sha2-nistp256, rsa-sha2-256/512 and ssh-rsa. Ciphers:
// chacha20-poly1305@openssh.com, aes128/256-gcm@openssh.com and
// aes128/192/256-ctr with hmac-sha2-256/512 (and -etm@openssh.com) or
// hmac-sha1. Rekeying after 1 GiB, 2^28 packets or an hour.
//
// The files: wire.bi (the encoding), cipher.bi (packet protection),
// kex.bi (negotiation and exchange), keys.bi (keys and signatures),
// bcrypt.bi and blowfish_pi.bi (bcrypt_pbkdf, for encrypted keys),
// knownhosts.bi (known_hosts and authorized_keys), transport.bi (the
// connection's state, packets and key exchanges), channel.bi (channels),
// client.bi, server.bi, agent.bi (ssh-agent, per OS in agent_*.bi). SFTP
// is std.net.ssh.sftp.

import std.crypto;
import std.encoding.base64;
import std.encoding.der;
import std.encoding.pem;
import std.io.fs;
import std.net;
import std.os;

// Message numbers (RFC 4250 section 4.1).
const MSG_DISCONNECT = 1;
const MSG_IGNORE = 2;
const MSG_UNIMPLEMENTED = 3;
const MSG_DEBUG = 4;
const MSG_SERVICE_REQUEST = 5;
const MSG_SERVICE_ACCEPT = 6;
const MSG_EXT_INFO = 7;
const MSG_KEXINIT = 20;
const MSG_NEWKEYS = 21;
const MSG_KEX_ECDH_INIT = 30;
const MSG_KEX_ECDH_REPLY = 31;
const MSG_USERAUTH_REQUEST = 50;
const MSG_USERAUTH_FAILURE = 51;
const MSG_USERAUTH_SUCCESS = 52;
const MSG_USERAUTH_BANNER = 53;
const MSG_USERAUTH_PK_OK = 60;          // also INFO_REQUEST and PASSWD_CHANGEREQ
const MSG_USERAUTH_INFO_RESPONSE = 61;
const MSG_GLOBAL_REQUEST = 80;
const MSG_REQUEST_SUCCESS = 81;
const MSG_REQUEST_FAILURE = 82;
const MSG_CHANNEL_OPEN = 90;
const MSG_CHANNEL_OPEN_CONFIRMATION = 91;
const MSG_CHANNEL_OPEN_FAILURE = 92;
const MSG_CHANNEL_WINDOW_ADJUST = 93;
const MSG_CHANNEL_DATA = 94;
const MSG_CHANNEL_EXTENDED_DATA = 95;
const MSG_CHANNEL_EOF = 96;
const MSG_CHANNEL_CLOSE = 97;
const MSG_CHANNEL_REQUEST = 98;
const MSG_CHANNEL_SUCCESS = 99;
const MSG_CHANNEL_FAILURE = 100;

// Disconnect reasons (RFC 4250 section 4.2.2).
const DISCONNECT_PROTOCOL_ERROR = 2;
const DISCONNECT_KEY_EXCHANGE_FAILED = 3;
const DISCONNECT_MAC_ERROR = 5;
const DISCONNECT_SERVICE_NOT_AVAILABLE = 7;
const DISCONNECT_HOST_KEY_NOT_VERIFIABLE = 9;
const DISCONNECT_BY_APPLICATION = 11;
const DISCONNECT_NO_MORE_AUTH_METHODS = 14;

// Channel open failure reasons (RFC 4254 section 5.1).
const OPEN_ADMINISTRATIVELY_PROHIBITED = 1;
const OPEN_CONNECT_FAILED = 2;
const OPEN_UNKNOWN_CHANNEL_TYPE = 3;
const OPEN_RESOURCE_SHORTAGE = 4;

// SshError is what the fallible calls return.
enum SshError {
    from net.NetError,
    Protocol(str why),                  // the peer broke the protocol (or sent what this does not support)
    Disconnected(int reason, str message), // the peer ended the connection with SSH_MSG_DISCONNECT
    Kex(str why),                       // no common algorithm, or a key exchange that failed
    HostKey(str why),                   // the server's host key was refused or did not sign the exchange
    Auth(str why),                      // authentication is needed, or a server gave up on it
    Key(str why),                       // a key that does not parse or cannot do what was asked
    KeyEncrypted,                       // the private key is protected by a passphrase, and none was given
    BadPassphrase,                      // the passphrase does not decrypt the key
    OpenFailed(int reason, str message), // the peer refused to open a channel
    Refused(str what),                  // the peer refused a request (exec, pty-req, tcpip-forward, ...)
    Closed,                             // the connection or channel is closed
    Timeout,
    Cancelled,
}

impl SshError {
    fn message(view self) : str {
        match self {
            NetError(e) => "ssh: {e}",
            Protocol(w) => "ssh: protocol error: {w}",
            Disconnected(r, m) => "ssh: disconnected by the peer ({r}): {m}",
            Kex(w) => "ssh: key exchange: {w}",
            HostKey(w) => "ssh: host key: {w}",
            Auth(w) => "ssh: authentication: {w}",
            Key(w) => "ssh: key: {w}",
            KeyEncrypted => "ssh: the key is encrypted with a passphrase",
            BadPassphrase => "ssh: wrong passphrase for the key",
            OpenFailed(r, m) => "ssh: channel open refused ({r}): {m}",
            Refused(w) => "ssh: refused: {w}",
            Closed => "ssh: closed",
            Timeout => "ssh: timed out",
            Cancelled => "ssh: cancelled",
        }
    }
}

// netError maps a socket error into SshError, keeping timeouts and
// cancellation as themselves.
fn netError(net.NetError e) : SshError {
    match e {
        Timeout => SshError.Timeout,
        Cancelled => SshError.Cancelled,
        Closed => SshError.Closed,
        _ => SshError.NetError(e),
    }
}

// homeDir is the user's home directory ($HOME, or %USERPROFILE%).
fn homeDir() : str { os.env("HOME") ?? os.env("USERPROFILE") ?? "" }
