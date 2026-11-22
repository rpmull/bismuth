// A top-level function named like a module this file imports would hide
// the module: an error naming both, not unknown names at each use (#365).
// error: 7:4: error: bank is already imported as privmods.bank at
import privmods.bank;

type A = bank.Account;
fn bank(view A a) : int { 0 }

fn main() {
    print("{bank(bank.Account.new("x"))}");
}
