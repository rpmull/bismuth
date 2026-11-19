// `priv fn` in an impl block is private to its module, like priv fields.
// error: 12:15: error: Account.audit is private to module privmods.bank
// error: 13:25: error: Account.blank is private to module privmods.bank
// error: 14:14: error: Account.balance is private to module privmods.bank
import privmods.bank;

fn main() {
    var a = bank.Account.new("ryan");
    ref a.deposit(5);
    let b = a.copyOf();
    print("{bank.checked(b)}");
    let ok = a.audit();
    let z = bank.Account.blank();
    let n = a.balance;
}
