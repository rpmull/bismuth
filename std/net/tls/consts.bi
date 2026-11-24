// TLS's numbers (RFC 8446, RFC 5246 and their registries) and the cipher
// suites, groups and signature schemes this implementation speaks.

const VERSION_12 = 0x0303;
const VERSION_13 = 0x0304;

// Record content types.
const CT_CHANGE_CIPHER_SPEC = 20;
const CT_ALERT = 21;
const CT_HANDSHAKE = 22;
const CT_APPLICATION_DATA = 23;

// Handshake message types.
const HS_HELLO_REQUEST = 0;
const HS_CLIENT_HELLO = 1;
const HS_SERVER_HELLO = 2;
const HS_NEW_SESSION_TICKET = 4;
const HS_END_OF_EARLY_DATA = 5;
const HS_ENCRYPTED_EXTENSIONS = 8;
const HS_CERTIFICATE = 11;
const HS_SERVER_KEY_EXCHANGE = 12;
const HS_CERTIFICATE_REQUEST = 13;
const HS_SERVER_HELLO_DONE = 14;
const HS_CERTIFICATE_VERIFY = 15;
const HS_CLIENT_KEY_EXCHANGE = 16;
const HS_FINISHED = 20;
const HS_KEY_UPDATE = 24;
const HS_MESSAGE_HASH = 254;

// Extensions.
const EXT_SERVER_NAME = 0;
const EXT_STATUS_REQUEST = 5;
const EXT_SUPPORTED_GROUPS = 10;
const EXT_EC_POINT_FORMATS = 11;
const EXT_SIGNATURE_ALGORITHMS = 13;
const EXT_ALPN = 16;
const EXT_SCT = 18;
const EXT_EXTENDED_MASTER_SECRET = 23;
const EXT_RECORD_SIZE_LIMIT = 28;
const EXT_SESSION_TICKET = 35;
const EXT_PRE_SHARED_KEY = 41;
const EXT_EARLY_DATA = 42;
const EXT_SUPPORTED_VERSIONS = 43;
const EXT_COOKIE = 44;
const EXT_PSK_KEY_EXCHANGE_MODES = 45;
const EXT_CERTIFICATE_AUTHORITIES = 47;
const EXT_POST_HANDSHAKE_AUTH = 49;
const EXT_SIGNATURE_ALGORITHMS_CERT = 50;
const EXT_KEY_SHARE = 51;
const EXT_RENEGOTIATION_INFO = 0xff01;

// Alerts.
const ALERT_CLOSE_NOTIFY = 0;
const ALERT_UNEXPECTED_MESSAGE = 10;
const ALERT_BAD_RECORD_MAC = 20;
const ALERT_RECORD_OVERFLOW = 22;
const ALERT_HANDSHAKE_FAILURE = 40;
const ALERT_BAD_CERTIFICATE = 42;
const ALERT_UNSUPPORTED_CERTIFICATE = 43;
const ALERT_CERTIFICATE_REVOKED = 44;
const ALERT_CERTIFICATE_EXPIRED = 45;
const ALERT_CERTIFICATE_UNKNOWN = 46;
const ALERT_ILLEGAL_PARAMETER = 47;
const ALERT_UNKNOWN_CA = 48;
const ALERT_ACCESS_DENIED = 49;
const ALERT_DECODE_ERROR = 50;
const ALERT_DECRYPT_ERROR = 51;
const ALERT_PROTOCOL_VERSION = 70;
const ALERT_INSUFFICIENT_SECURITY = 71;
const ALERT_INTERNAL_ERROR = 80;
const ALERT_INAPPROPRIATE_FALLBACK = 86;
const ALERT_USER_CANCELED = 90;
const ALERT_NO_RENEGOTIATION = 100;
const ALERT_MISSING_EXTENSION = 109;
const ALERT_UNSUPPORTED_EXTENSION = 110;
const ALERT_UNRECOGNIZED_NAME = 112;
const ALERT_CERTIFICATE_REQUIRED = 116;
const ALERT_NO_APPLICATION_PROTOCOL = 120;

// alertName is an alert description's RFC name.
fn alertName(int d) : str {
    match d {
        0 => "close_notify",
        10 => "unexpected_message",
        20 => "bad_record_mac",
        22 => "record_overflow",
        40 => "handshake_failure",
        42 => "bad_certificate",
        43 => "unsupported_certificate",
        44 => "certificate_revoked",
        45 => "certificate_expired",
        46 => "certificate_unknown",
        47 => "illegal_parameter",
        48 => "unknown_ca",
        49 => "access_denied",
        50 => "decode_error",
        51 => "decrypt_error",
        70 => "protocol_version",
        71 => "insufficient_security",
        80 => "internal_error",
        86 => "inappropriate_fallback",
        90 => "user_canceled",
        100 => "no_renegotiation",
        109 => "missing_extension",
        110 => "unsupported_extension",
        112 => "unrecognized_name",
        116 => "certificate_required",
        120 => "no_application_protocol",
        _ => "alert {d}",
    }
}

// Cipher suites.
const TLS_AES_128_GCM_SHA256 = 0x1301;
const TLS_AES_256_GCM_SHA384 = 0x1302;
const TLS_CHACHA20_POLY1305_SHA256 = 0x1303;
const TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256 = 0xc02b;
const TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384 = 0xc02c;
const TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256 = 0xc02f;
const TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384 = 0xc030;
const TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256 = 0xcca8;
const TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256 = 0xcca9;
const TLS_EMPTY_RENEGOTIATION_INFO_SCSV = 0x00ff;
const TLS_FALLBACK_SCSV = 0x5600;

// AEADs.
const AEAD_AES_128_GCM = 1;
const AEAD_AES_256_GCM = 2;
const AEAD_CHACHA20_POLY1305 = 3;

// Key exchange of a TLS 1.2 suite: the certificate's key kind.
const KX_ECDHE_ECDSA = 1;
const KX_ECDHE_RSA = 2;

// Suite is what a cipher suite fixes.
struct Suite {
    int id;
    int aead;
    crypto.Hash hash;
    bool tls13;
    int kx;          // TLS 1.2: KX_ECDHE_ECDSA or KX_ECDHE_RSA

    fn keyLen(view self) : int { self.aead == AEAD_AES_128_GCM ? 16 : 32 }

    fn name(view self) : str { suiteName(self.id) }
}

fn suiteOf(int id) : Suite? {
    match id {
        0x1301 => Suite { id: id, aead: AEAD_AES_128_GCM, hash: crypto.Hash.Sha256, tls13: true, kx: 0 },
        0x1302 => Suite { id: id, aead: AEAD_AES_256_GCM, hash: crypto.Hash.Sha384, tls13: true, kx: 0 },
        0x1303 => Suite { id: id, aead: AEAD_CHACHA20_POLY1305, hash: crypto.Hash.Sha256, tls13: true, kx: 0 },
        0xc02b => Suite { id: id, aead: AEAD_AES_128_GCM, hash: crypto.Hash.Sha256, tls13: false, kx: KX_ECDHE_ECDSA },
        0xc02c => Suite { id: id, aead: AEAD_AES_256_GCM, hash: crypto.Hash.Sha384, tls13: false, kx: KX_ECDHE_ECDSA },
        0xc02f => Suite { id: id, aead: AEAD_AES_128_GCM, hash: crypto.Hash.Sha256, tls13: false, kx: KX_ECDHE_RSA },
        0xc030 => Suite { id: id, aead: AEAD_AES_256_GCM, hash: crypto.Hash.Sha384, tls13: false, kx: KX_ECDHE_RSA },
        0xcca8 => Suite { id: id, aead: AEAD_CHACHA20_POLY1305, hash: crypto.Hash.Sha256, tls13: false, kx: KX_ECDHE_RSA },
        0xcca9 => Suite { id: id, aead: AEAD_CHACHA20_POLY1305, hash: crypto.Hash.Sha256, tls13: false, kx: KX_ECDHE_ECDSA },
        _ => null,
    }
}

fn suiteName(int id) : str {
    match id {
        0x1301 => "TLS_AES_128_GCM_SHA256",
        0x1302 => "TLS_AES_256_GCM_SHA384",
        0x1303 => "TLS_CHACHA20_POLY1305_SHA256",
        0xc02b => "TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256",
        0xc02c => "TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384",
        0xc02f => "TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256",
        0xc030 => "TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384",
        0xcca8 => "TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256",
        0xcca9 => "TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256",
        _ => "0x{id:x}",
    }
}

// The suites offered and accepted, in preference order. Where std.crypto
// runs AES-GCM on the CPU's AES and carry-less multiply instructions
// (crypto.aesInstructions: AES-NI and PCLMULQDQ, arm64's AES and PMULL)
// AES-128-GCM comes first, as rustls and quinn put it, being about twice
// as fast as ChaCha20-Poly1305 there; without them ChaCha20-Poly1305 does,
// AES-GCM's bitsliced software being far slower.
fn suites13() : List<int> {
    if aesFirst() { return [TLS_AES_128_GCM_SHA256, TLS_AES_256_GCM_SHA384, TLS_CHACHA20_POLY1305_SHA256]; }
    [TLS_CHACHA20_POLY1305_SHA256, TLS_AES_128_GCM_SHA256, TLS_AES_256_GCM_SHA384]
}

fn suites12() : List<int> {
    if aesFirst() {
        return [
            TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384,
            TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256, TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256,
            TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384, TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256,
        ];
    }
    [
        TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256, TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256,
        TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384, TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256,
        TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256, TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384,
    ]
}

// aesFirst reports whether the suite lists put AES-GCM first: whether
// std.crypto's AES-GCM is on the CPU's instructions (asked once).
fn aesFirst() : bool { crypto.aesInstructions() }

fn allSuites() : List<int> {
    var out = suites13();
    ref out.append(suites12());
    out
}

fn isTls13Suite(int id) : bool { id >= 0x1301 && id <= 0x1303 }

// Named groups.
const GROUP_SECP256R1 = 0x0017;
const GROUP_X25519 = 0x001d;

fn groups() : List<int> { [GROUP_X25519, GROUP_SECP256R1] }

// Signature schemes.
const SIG_RSA_PKCS1_SHA256 = 0x0401;
const SIG_RSA_PKCS1_SHA384 = 0x0501;
const SIG_RSA_PKCS1_SHA512 = 0x0601;
const SIG_ECDSA_P256_SHA256 = 0x0403;
const SIG_ECDSA_P384_SHA384 = 0x0503;
const SIG_RSA_PSS_SHA256 = 0x0804;
const SIG_RSA_PSS_SHA384 = 0x0805;
const SIG_RSA_PSS_SHA512 = 0x0806;
const SIG_ED25519 = 0x0807;

// verifySchemes are the signature schemes accepted from a peer, in
// preference order (PKCS#1 v1.5 for TLS 1.2 and certificates only).
fn verifySchemes() : List<int> {
    [
        SIG_ED25519, SIG_ECDSA_P256_SHA256, SIG_ECDSA_P384_SHA384, SIG_RSA_PSS_SHA256,
        SIG_RSA_PSS_SHA384, SIG_RSA_PSS_SHA512, SIG_RSA_PKCS1_SHA256, SIG_RSA_PKCS1_SHA384,
        SIG_RSA_PKCS1_SHA512,
    ]
}

// The last eight bytes of a TLS 1.3 server's random when it negotiates
// TLS 1.2 (RFC 8446 4.1.3): "DOWNGRD" and 1.
fn downgradeMarker() : List<u8> { [0x44, 0x4f, 0x57, 0x4e, 0x47, 0x52, 0x44, 0x01] }

// The random of a HelloRetryRequest: SHA-256("HelloRetryRequest").
fn hrrRandom() : List<u8> {
    [
        0xcf, 0x21, 0xad, 0x74, 0xe5, 0x9a, 0x61, 0x11, 0xbe, 0x1d, 0x8c, 0x02, 0x1e, 0x65, 0xb8, 0x91,
        0xc2, 0xa2, 0x11, 0x16, 0x7a, 0xbb, 0x8c, 0x5e, 0x07, 0x9e, 0x09, 0xe2, 0xc8, 0xa8, 0x33, 0x9c,
    ]
}
