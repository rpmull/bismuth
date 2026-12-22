// Trust anchors on the ESP32 chips: there are none but what the program
// brings (Roots.add, or SSL_CERT_FILE where it has files).

fn pathListSep() : str { ":" }

fn osRoots(ref Roots roots) : void ! X509Error {}

fn osVerify(view List<Certificate> chain, view str name, Purpose purpose) : bool { false }
