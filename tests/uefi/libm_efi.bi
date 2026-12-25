// libm_efi: libmcases under UEFI: the C math functions give musl's bits.
import testio;
import libmcases;

fn main() {
    unsafe { testio.begin(); }
    let ok = libmcases.run();
    unsafe { testio.finish(ok); }
}
