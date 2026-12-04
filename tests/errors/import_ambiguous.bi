// A type two imported modules have can't be named without a prefix: the
// error names the prefixed forms, in every position a type is named.
import imptypes.one;
import imptypes.two as other;

fn take(Item i) {}   // error: Item is ambiguous: more than one imported module has it; write one.Item or other.Item

fn main() {
    let a = one.Item {};
    let b = Item {};          // error: 10:13: error: Item is ambiguous
    let c = Item.default();   // error: 11:13: error: Item is ambiguous
    let d = one.make();
}
