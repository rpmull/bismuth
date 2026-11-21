// error: needs the static function `fn allocZeroed(int size) : *u8`
// error: needs the static function `fn free(*u8 p)`
// error: a program has one @allocator: Bad is one already
@allocator
struct Bad {
    fn alloc(int size) : *u8 unsafe { cMalloc(size) }
    fn realloc(*u8 p, int size) : *u8 unsafe { cRealloc(p, size) }
    fn free(*u8 p, int size) unsafe { cFree(p); }
}

@allocator
struct Another {
    fn alloc(int size) : *u8 unsafe { cMalloc(size) }
}

fn main() {}
