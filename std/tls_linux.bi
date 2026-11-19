// tls on Linux: the distribution's OpenSSL.

@cname("signal") extern c fn c_signal(i32 sig, *u8 handler) : *u8;

fn sslLibNames() : List<str> { ["libssl.so.3", "libssl.so.1.1", "libssl.so"] }

// OpenSSL writes to sockets with write(2), so a peer that has gone away
// would raise SIGPIPE: ignore it (SIG_IGN), as plain sockets do with
// MSG_NOSIGNAL.
fn ignoreSigpipe() unsafe { c_signal(13, mem.offset(mem.null<u8>(), 1)); }
