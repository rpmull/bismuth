// dl on Windows: LoadLibraryA, GetProcAddress and FreeLibrary.

@link("kernel32") extern c fn LoadLibraryA(*u8 name) : *u8;
@link("kernel32") extern c fn GetProcAddress(*u8 module, *u8 name) : *u8;
@link("kernel32") extern c fn FreeLibrary(*u8 module) : i32;

const CRT = "ucrtbase.dll";

fn sysOpen(str name) : *u8 -> unsafe { LoadLibraryA(name.cstr()) };

fn sysSym(*u8 h, str name) : *u8 -> unsafe { GetProcAddress(h, name.cstr()) };

fn sysClose(*u8 h) -> unsafe { FreeLibrary(h); };
