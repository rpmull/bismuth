// core.fields<T>(): a struct's size, flags and fields (offset, name, type),
// which std.db.sqlite reads to fill structs from rows. Inherited fields
// come first, distinct types are given as their base type, and anything
// but a struct gives "".
distinct type EntityId = u16;

struct Point { f32 x; f32 y; }
struct Named : Point { str name; }
struct Pixel packed { u8 r; u8 g; u16 v; }

struct Comp {
    int entity;
    virtual fn name(view self) : str { "comp" }
}

struct Pair<A, B> { A a; B b; }

struct Tagged {
    EntityId id;
    EntityId? owner;
    List<u8> data;
    bool? on;
}

fn show(str name, str desc) { print("{name}: [{desc.replace("\n", " | ")}]"); }

fn main() {
    show("Point", core.fields<Point>());
    show("Named", core.fields<Named>());
    show("Pixel", core.fields<Pixel>());
    show("Comp", core.fields<Comp>());
    show("Pair", core.fields<Pair<str, int>>());
    show("Tagged", core.fields<Tagged>());
    show("int", core.fields<int>());
    show("str?", core.fields<str?>());
    let d = core.fields<Named>();
    print("same text each time: {d == core.fields<Named>()}, sizeof {sizeof(Named)}");
}
