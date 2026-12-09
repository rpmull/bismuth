// floats_efi: floatcases (tests/uefi, given with -I) under AArch64 UEFI, to
// print what floats.bi prints on the host.
import testio;
import floatcases;

fn main() {
    unsafe { testio.begin(); }
    floatcases.run();
    unsafe { testio.finish(true); }
}
