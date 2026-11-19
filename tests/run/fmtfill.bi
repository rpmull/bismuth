// Format specs take any fill character before an alignment: [[fill]align].
fn main() {
    let name = "bob";
    print("[{name:*^9}]");
    print("[{name:_^9}]");
    print("[{name:=<6}]");
    print("[{name:#>6}]");
    print("[{name:-^9}]");
    print("[{name:.>8}]");
    print("[{name:x^7}]");
    print("[{42:*>6}]");
    print("[{7:_<4}]");
    let big = true;
    print("[{big ? 1 : 2}]");
    print("[{big ? name : name}]");
}
