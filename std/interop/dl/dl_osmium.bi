// dl on Osmium OS (OSMX): programs are linked statically and OSMX has no
// dynamic loader yet, so open finds no library (null) and sym no symbol.

const CRT = "libc";

fn sysOpen(str name) : *u8 unsafe { mem.null<u8>() }

fn sysSym(*u8 h, str name) : *u8 unsafe { mem.null<u8>() }

fn sysClose(*u8 h) { }
