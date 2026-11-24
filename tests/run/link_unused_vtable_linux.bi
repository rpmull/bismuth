// The virtual methods of a struct the program never makes are left out
// with what they call (#535): this @link library does not exist, so the
// program would not start if Gpu's vtable were kept. Shape's family is
// made, and calls its overrides.
@link("bismuthnosuchlib") extern c fn noSuchBind(i32 x) : i32;

struct Gpu {
    str name;

    virtual fn bind(ref self) : i32 unsafe { noSuchBind(1) }
}

struct GpuPbr : Gpu {
    fn bind(ref self) : i32 unsafe { noSuchBind(2) }
}

fn neverMade(str n) : Shared<Gpu> { new GpuPbr { name: n } }

struct Shape {
    virtual fn area(view self) : f32 { 0.0 }
    virtual fn name(view self) : str { "shape" }
}

struct Square : Shape {
    f32 side;

    fn area(view self) : f32 { self.side * self.side }
    fn name(view self) : str { "square" }
}

fn main() {
    let List<Shared<Shape>> shapes = [new Shape {}, new Square { side: 3.0 }];
    for s in shapes { print("{s.name()} {s.area()} {s is Square}"); }
}
