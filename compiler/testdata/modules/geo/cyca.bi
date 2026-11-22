// cyca and cycb import each other; cycb's impl of cyca.A resolves (#326)
import geo.cycb;

struct A { int v = 1; }
