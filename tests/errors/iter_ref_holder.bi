// Passing by ref a struct that holds a for loop's iterable, to a function
// that may change the iterable: the change may free the elements the loop
// holds (#224). A callee that changes only other fields is fine.
// error: 27:18: error: cannot pass c by ref inside a for loop over c.ty.fields[...]
// error: 30:14: error: cannot pass c by ref inside a for loop over c.ty.fields[...]
struct Types { List<List<int>> fields; int count; }
struct Ctx { Types ty; List<str> log; }
impl Ctx {
    fn grow(ref self, int i) { ref self.ty.fields[i].push(i); }
    fn note(ref self, int f) { ref self.log.push("field {f}"); self.ty.count += 1; }
}
fn addField(ref Ctx c, int i) {
    for k in 0..100 { ref c.ty.fields[i].push(k); }
}
fn viaHelper(ref Ctx c, int i) { addField(ref c, i); }
fn count(ref Ctx c) { c.ty.count += 1; }
fn main() {
    var c = Ctx { ty: Types { fields: [[1, 2]], count: 0 }, log: List<str>() };
    for f in c.ty.fields[0] {
        count(ref c);
        ref c.note(f);
    }
    for f in c.ty.fields[0].clone() {
        addField(ref c, 0);
    }
    for f in c.ty.fields[0] {
        viaHelper(ref c, 0);
    }
    for f in c.ty.fields[0] {
        ref c.grow(0);
    }
    print("{c.ty.count}");
}
