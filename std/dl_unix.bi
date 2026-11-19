// dl on Linux and macOS: dlopen, dlsym and dlclose from the C library.

extern c fn dlopen(*u8 name, i32 flags) : *u8;
extern c fn dlsym(*u8 handle, *u8 name) : *u8;
extern c fn dlclose(*u8 handle) : i32;

fn sysOpen(str name) : *u8 -> unsafe { dlopen(name.cstr(), RTLD_NOW) };

fn sysSym(*u8 h, str name) : *u8 -> unsafe { dlsym(h, name.cstr()) };

fn sysClose(*u8 h) -> unsafe { dlclose(h); };
