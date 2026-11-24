// A generic struct extending a plain one: each instance is a struct of
// the family, overriding its virtual methods (super calls included),
// held as Shared<Hook>, told apart by is and as, its fields dropped
// through the base handle; and one level further down a family.

struct Noisy {
    str name;
    fn drop(ref self) { print("drop {self.name}"); }
    fn clone(view self) : Noisy { Noisy { name: "{self.name}'" } }
}

struct Hook {
    int id = 0;
    virtual fn fire(ref self) : str {
        self.id += 1;
        "base {self.id}"
    }
    virtual fn kind(view self) : str;
}

struct Fire<T> : Hook {
    T payload;
    List<T> more = [];
    fn fire(ref self) : str {
        let s = ref super.fire();
        "fire {self.payload} after {s}"
    }
    fn kind(view self) : str { "Fire" }
    fn get(view self) : T { self.payload }
}

struct Other : Hook {
    fn kind(view self) : str { "Other" }
}

struct Mid : Hook {
    str tag = "mid";
    fn kind(view self) : str { "Mid {self.tag}" }
}

struct Leaf<T> : Mid {
    T value;
    fn kind(view self) : str { "Leaf {self.value} under {super.kind()}" }
}

fn make<T>(T x) : Shared<Hook> { new Fire<T> { id: 10, payload: x } }

fn main() {
    let f = Fire<int> { id: 1, payload: 3 };
    print("{f.kind()} {f.get()} {f.payload}");
    {
        var List<Shared<Hook>> hooks = [make(7), make("x"), new Other { id: 4 }, new Leaf<f64> { value: 2.5 }];
        ref hooks.push(make(Noisy { name: "n" }));
        for h in hooks {
            var hh = h;
            let first = ref hh.fire();
            let second = ref hh.fire();
            print("{hh.kind()}: {first} / {second}; is Fire<int> {hh is Fire<int>}, Fire<str> {hh is Fire<str>}, Mid {hh is Mid}");
            let fi = hh as Fire<int>;
            if fi != null { print("  as Fire<int>: {fi.get()}"); }
            let fs = hh as Fire<str>;
            if fs != null { print("  as Fire<str>: {fs.get()}"); }
        }
        print("dropping the hooks");
    }
    print("done");
}
