fn main() {
    var List<int>? xs = [1, 2, 3];
    if xs != null {
        for x in xs {
            xs = [4, 5]; // error: cannot change xs inside a for loop over it
            print("{x}");
        }
    }
}
