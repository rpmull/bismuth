// notes_test.bi: the domain on its own, no server. Run it with
// `bic run notes_test.bi`.

import notes;

fn main() {
    var book = notes.Notebook {};
    let a = (ref book.add(notes.Draft { title: "  first  " })).expect("a fine draft");
    assert(a.id == 1 && a.title == "first", "trimmed, numbered from 1");

    assert((ref book.add(notes.Draft { title: "   " })).isErr(), "a blank title is refused");
    assert((ref book.add(notes.Draft { title: "x".repeat(81) })).isErr(), "so is a long one");

    let b = (ref book.add(notes.Draft { title: "second", body: "more" })).expect("fine");
    let List<int> ids = [1, 2];
    assert(book.all().map(n => n.id) == ids, "oldest first");

    (ref book.remove(1)).expect("note 1 is there");
    assert(book.get(1).isErr(), "and now it isn't");
    assert(notes.parseId("0").isErr() && notes.parseId("x").isErr(), "ids are positive numbers");

    print("notes: ok");
}
