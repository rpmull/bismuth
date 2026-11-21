// An index out of range stops the program with a message on stderr.

fn main() {
    let xs = [1, 2, 3];
    print("before");
    var i = 0;
    while i < 5 {
        print("{xs[i]}");
        i += 1;
    }
    print("not reached");
}
