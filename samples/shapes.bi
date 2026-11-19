// Enums that carry data, exhaustive `match`, and folding a list.
//
//   bic run shapes.bi

enum Shape {
    Circle(f32 r),
    Rect(f32 w, f32 h),
    Triangle(f32 base, f32 height),
}

fn area(Shape s) : f32 {
    match s {
        Circle(r) => PI * r * r,
        Rect(w, h) => w * h,
        Triangle(b, h) => 0.5 * b * h,
    }
}

fn name(Shape s) : str {
    match s {
        Circle(r) => r > 1.0 ? "big circle" : "circle",
        Rect(w, h) => w == h ? "square" : "rectangle",
        Triangle(b, h) => b > h ? "wide triangle" : "tall triangle",
    }
}

fn main() {
    let List<Shape> shapes = [
        Shape.Circle(1.0),
        Shape.Rect(2.0, 3.0),
        Shape.Rect(4.0, 4.0),
        Shape.Triangle(6.0, 2.0),
    ];
    for s in shapes {
        print("{name(s)}: area {area(s):.2}");
    }
    let total = shapes.map(s => area(s)).sum();
    print("total area {total:.2}");
    let big = shapes.countWhere(s => area(s) > 5.0);
    print("{big} shapes are bigger than 5");
}
