// tls on Windows: an OpenSSL build's DLLs on the DLL search path (PATH),
// or the Shining Light installer's default directory.

fn sslLibNames() : List<str> {
    [
        "libssl-3-x64.dll",
        "libssl-1_1-x64.dll",
        r"C:\Program Files\OpenSSL-Win64\bin\libssl-3-x64.dll",
        r"C:\Program Files\OpenSSL\bin\libssl-3-x64.dll",
    ]
}

// Winsock has no SIGPIPE.
fn ignoreSigpipe() {}
