// The smallest Bismuth program: a `main` and a print.
//
//   bic run hello.bi
//   bic build hello.bi && ./hello      (x86-64 Linux)

fn main() -> {
    print("hello from Bismuth");
    let name = "world";
    print("hello, {name}!");
}
