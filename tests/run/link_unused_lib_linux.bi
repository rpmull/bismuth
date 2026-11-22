// A @link library none of whose functions the program calls is not a
// DT_NEEDED dependency (#369): this one does not exist, so the program
// would not start if it were.
@link("bismuthnosuchlib") extern c fn noSuchFn() : int;

fn never() : int unsafe { noSuchFn() }

fn main() {
    print("started");
}
