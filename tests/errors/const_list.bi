// error: const NOT_CONST must be a compile-time constant (a List is built at run time; a fixed array of constants is one: const [1]T NOT_CONST = [...])
const List<int> NOT_CONST = [1];

fn main() {
    print("{NOT_CONST}");
}
