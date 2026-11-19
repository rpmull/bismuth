// Module for tests/errors/priv_method.bi: private methods are callable
// anywhere in this module, including from another impl block.
struct Account {
    str owner;
    priv int cents = 0;
}

impl Account {
    fn new(str owner) : Account { Account { owner: owner } }
    priv fn audit(view self) : bool { self.cents >= 0 }
    priv fn blank() : Account { Account { owner: "" } }
    priv fn balance(view self) : int { self.cents }
}

impl Account {
    fn deposit(ref self, int c) {
        self.cents += c;
        if !self.audit() { self.cents = 0; }
    }
    fn copyOf(view self) : Account {
        var a = Account.blank();
        a.owner = self.owner;
        a.cents = self.balance;
        a
    }
}

fn checked(Account a) : bool { a.audit() }
