// error: may be null
struct P { str name; }
fn main() -> {
    let P? me = null;
    print(me.name);
}
