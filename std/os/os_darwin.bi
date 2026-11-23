// os on macOS: where environ is.

// OS is the operating system the program was built for (see os.bi).
const OS = "macos";

@cname("_NSGetEnviron") extern c fn c_nsGetEnviron() : ***u8;

fn environ() : **u8 unsafe { c_nsGetEnviron()[0] }
