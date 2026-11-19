// Generic functions with constraints, and a generic struct with methods.
//
//   bic run generics.bi

fn largest<T: Ord>(T a, T b) : T -> a > b ? a : b;

struct Stack<T> {
    List<T> items;
}

impl<T> Stack<T> {
    fn new() : Stack<T> -> Stack<T> { items: List<T>() };

    fn push(ref self, T item) -> {
        ref self.items.push(item);
    }

    fn pop(ref self) : T? -> ref self.items.pop();

    fn size(view self) : int -> self.items.len;
}

fn main() -> {
    print("largest {largest(3, 9)} {largest(2.5, 1.5)} {largest("apple", "pear")}");

    var nums = Stack<int>.new();
    for i in 1..=5 { ref nums.push(i * 10); }
    print("stack of {nums.size()} ints");
    let top = ref nums.pop();
    print("popped {top ?? -1}, {nums.size()} left");

    var words = Stack<str>.new();
    ref words.push("first");
    ref words.push("second");
    for i in 0..3 {
        let w = ref words.pop();
        print("pop {i + 1}: {w ?? "nothing"}");
    }
}
