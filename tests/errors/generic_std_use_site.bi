// An error in the body of a std generic instance names where the program
// asked for it.
// error: S values are not ordered (define opCmp) (in sort, used at
// error: generic_std_use_site.bi:14:11)
// error: S values are not ordered (define opCmp) (in max, used at
// error: generic_std_use_site.bi:15:15)

struct S {
    int a;
}

fn main() {
    var List<S> xs = [S { a: 1 }];
    ref xs.sort();
    print("{xs.max()}");
}
