// a postfix ! followed by is or as parses as an unwrap, then the type test (#792)
struct Component {
    int id = 0;
    virtual fn name(view self) : str { "component" }
}

struct Spinner : Component {
    f32 speed = 2.0;
    fn name(view self) : str { "spinner" }
}

struct Light : Component {
    fn name(view self) : str { "light" }
}

struct Slot { Shared<Component>? item = null; }

fn find(view List<Slot> slots, int i) : Shared<Component>? { slots[i].item }

fn main() {
    let List<Slot> slots = [Slot { item: new Spinner { id: 1 } }, Slot { item: new Light { id: 2 } }, Slot {}];
    let a = slots[0].item! is Spinner;
    let b = slots[1].item! is Spinner;
    let s = slots[0].item! as Spinner;
    let l = slots[1].item! as Spinner;
    print("{a} {b} {s != null} {l == null}");
    // in a condition, after a call, and with what binds looser than the test
    if find(slots, 1)! is Light && !(find(slots, 0)! is Light) { print("light at 1"); }
    let speed = (slots[0].item! as Spinner)?.speed ?? 0.0;
    let both = slots[0].item! is Spinner == true;
    print("{speed} {both} {find(slots, 0)!.name()} {find(slots, 1)!.name()}");
    // the forms #338 settled still hold beside it
    let int? n = 5;
    let List<int>? xs = [3, 4];
    print("{n! - 1} {xs![1]} {slots[2].item == null}");
}
