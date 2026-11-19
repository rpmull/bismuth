// Errors as values (`T ! E` and `?`), and nullables (`T?`, `?.`, `??`).
//
//   bic run results.bi

enum ParseErr { Empty, NotANumber(str text), Negative(int value) }
enum AppError { from ParseErr, TooBig }

fn parseCount(str text) : int ! ParseErr -> {
    let t = text.trim();
    if t == "" { return ParseErr.Empty; }
    let n = t.parseInt().or(-1);
    if n == -1 && t != "-1" { return ParseErr.NotANumber(t); }
    if n < 0 { return ParseErr.Negative(n); }
    n
}

// `?` hands a ParseErr up; AppError converts it because it says `from ParseErr`.
fn total(str a, str b) : int ! AppError -> {
    let x = parseCount(a)?;
    let y = parseCount(b)?;
    if x + y > 1000 { return AppError.TooBig; }
    x + y
}

struct User {
    str  name;
    str? nickname = null;
}

fn main() -> {
    for text in ["42", "  7 ", "", "seven", "-3"] {
        match parseCount(text) {
            Ok(n) => print("[{text}] -> {n}"),
            Err(e) => print("[{text}] -> error {e}"),
        }
    }

    print("total {total("40", "2")}");
    print("total {total("40", "x")}");
    print("total {total("999", "2")}");
    print("with a fallback: {total("", "1").or(0)}");

    let List<User> users = [
        User { name: "ryan", nickname: "rp" },
        User { name: "alex" },
    ];
    for u in users {
        print("{u.name} goes by {u.nickname ?? u.name}");
    }
    let found = users.find(u => u.name == "alex");
    print("found {found?.name ?? "nobody"}");
    let missing = users.find(u => u.name == "sam");
    print("missing {missing?.name ?? "nobody"}");
    if found != null {
        print("alex has a nickname: {found.nickname != null}");
    }
}
