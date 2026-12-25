// libm_efi: libmcases (tests/uefi, given with -I) under AArch64 UEFI: the C
// math functions give musl's bits there too.
import testio;
import libmcases;

fn main() {
    unsafe { testio.begin(); }
    let ok = libmcases.run();
    unsafe { testio.finish(ok); }
}
