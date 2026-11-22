// An import under the name of a function declared above it in the file
// would replace the function: an error naming both (#365).
// error: 5:1: error: bank is already declared at
fn bank() : int { 0 }
import privmods.bank;

fn main() {
    print("{bank()}");
}
