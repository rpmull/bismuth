enum Kind { Square, Oblong }

struct Rect {
    int w;
    int h;
}

fn square(int s) : Rect { Rect { w: s, h: s } }

fn area(view Rect r) : int { r.w * r.h }

fn kindOf(view Rect r) : Kind { if r.w == r.h { Kind.Square } else { Kind.Oblong } }
