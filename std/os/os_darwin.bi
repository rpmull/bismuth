// os on macOS: where environ is.

@cname("_NSGetEnviron") extern c fn c_nsGetEnviron() : ***u8;

fn environ() : **u8 unsafe { c_nsGetEnviron()[0] }
