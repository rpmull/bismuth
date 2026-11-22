// Calling a lambda that changes a list makes slices of that list stale,
// as changing the list directly does.
// error: 9:13: error: s is a slice of xs, which was changed after it was taken and may have freed the elements it views
fn main() {
    var List<str> xs = ["a", "b"];
    let grow = () => { for i in 0..200 { ref xs.push("string number {i}"); } };
    let s = xs.asSlice();
    grow();
    print("{s[0]}");
}
