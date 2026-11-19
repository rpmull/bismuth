// tls on macOS: OpenSSL from Homebrew or MacPorts. The system's own
// /usr/lib/libssl.dylib is not meant to be loaded by programs (it aborts
// them), so it is not tried.

fn sslLibNames() : List<str> {
    [
        "/opt/homebrew/opt/openssl@3/lib/libssl.3.dylib",
        "/usr/local/opt/openssl@3/lib/libssl.3.dylib",
        "/opt/homebrew/lib/libssl.3.dylib",
        "/usr/local/lib/libssl.3.dylib",
        "/opt/local/lib/libssl.3.dylib",
        "/opt/homebrew/opt/openssl@1.1/lib/libssl.1.1.dylib",
        "/usr/local/opt/openssl@1.1/lib/libssl.1.1.dylib",
    ]
}

// Sockets already have SO_NOSIGPIPE (net's sockInit).
fn ignoreSigpipe() {}
