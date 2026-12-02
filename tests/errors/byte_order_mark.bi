fn main() { let int x = "s"; }
// A leading byte order mark is skipped and columns on line 1 count from the
// first character after it (#679).
// error: byte_order_mark.bi:1:25: error: type mismatch: expected i64, got str
