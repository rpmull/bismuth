// floats_efi: floatcases under UEFI (bic build --target uefi), to print
// what floats.bi prints on the host.
import testio;
import floatcases;

fn main() {
    unsafe { testio.begin(); }
    floatcases.run();
    unsafe { testio.finish(true); }
}
